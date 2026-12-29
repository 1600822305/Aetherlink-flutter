import 'dart:async';

import 'package:aetherlink_devtools/aetherlink_devtools.dart';
import 'package:aetherlink_perf/aetherlink_perf.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:aetherlink_flutter/app/di/agent_browser_access.dart';
import 'package:aetherlink_flutter/app/di/app_main_mode.dart';
import 'package:aetherlink_flutter/app/di/behavior_settings_access.dart';
import 'package:aetherlink_flutter/app/di/mobile_background_access.dart';
import 'package:aetherlink_flutter/app/di/windows_desktop_access.dart';
import 'package:aetherlink_flutter/app/devtools/perf_report_exporter.dart';
import 'package:aetherlink_flutter/app/router/app_router.dart';
import 'package:aetherlink_flutter/app/theme/app_theme.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/browser/browser_tool.dart';
import 'package:aetherlink_flutter/shared/services/mobile_background.dart';
import 'package:aetherlink_flutter/shared/services/windows_desktop.dart';
import 'package:aetherlink_flutter/shared/utils/haptics.dart';
import 'package:aetherlink_flutter/shared/widgets/ime_editing_panel_support.dart';
import 'package:aetherlink_flutter/features/settings/application/font_settings_controller.dart';
import 'package:aetherlink_flutter/features/settings/application/font_size_controller.dart';
import 'package:aetherlink_flutter/features/settings/application/dev_tools_button_controller.dart';
import 'package:aetherlink_flutter/features/settings/application/dev_tools_button_position_controller.dart';
import 'package:aetherlink_flutter/features/settings/application/display_refresh_rate_controller.dart';
import 'package:aetherlink_flutter/features/settings/application/mobile_background_settings_controller.dart';
import 'package:aetherlink_flutter/features/buddy/application/buddy_overlay_controller.dart';
import 'package:aetherlink_flutter/features/buddy/presentation/buddy_floating_pet.dart';
import 'package:aetherlink_flutter/features/settings/application/perf_monitor_controller.dart';
import 'package:aetherlink_flutter/features/settings/application/theme_mode_controller.dart';
import 'package:aetherlink_flutter/features/settings/domain/app_theme_mode.dart';
import 'package:aetherlink_flutter/features/theming/application/theme_controller.dart';
import 'package:aetherlink_flutter/features/voice/application/tts_controller.dart';
import 'package:aetherlink_flutter/features/welcome/application/onboarding_controller.dart';
import 'package:aetherlink_flutter/features/terminal/application/terminal_keep_alive.dart';
import 'package:aetherlink_flutter/features/workspace/application/workspace_session_pool.dart';

/// Root application widget (composition root).
///
/// It only wires features together (no business logic): it watches the active
/// [ThemeController] + [ThemeModeController] + [FontSizeController] and feeds
/// the resulting `ThemeData` and `ThemeMode` into the go_router-driven
/// `MaterialApp`. Swapping any of them at runtime rebuilds the app's appearance
/// without recreating the router.
class AetherlinkApp extends ConsumerStatefulWidget {
  const AetherlinkApp({super.key});

  @override
  ConsumerState<AetherlinkApp> createState() => _AetherlinkAppState();
}

class _AetherlinkAppState extends ConsumerState<AetherlinkApp>
    with WidgetsBindingObserver {
  /// Created once, the moment the persisted onboarding flag first resolves, so
  /// theme rebuilds (and the later `markStarted()` flip) never recreate it and
  /// reset navigation. First-time users land on the welcome page; the decision
  /// is read from the now-persisted `first-time-user` flag.
  GoRouter? _router;
  final _devToolsDrag = PerfActionTracker();

  /// The last route the user was on before opening the DevTools page, so the
  /// floating button can return there when tapped while DevTools is open
  /// (mirrors the web's `previousPageRef`). Defaults to the chat home.
  String _lastNonDevToolsPath = AppRouter.chatPath;

  /// 悬浮按钮的导航正在进行（防止连点时重复 push / pop）。
  bool _devToolsNavigating = false;

  /// 当前最上层页面的地址（含 push 上来的页面）。`routeInformationProvider`
  /// 只在 go / 浏览器地址变化时更新，push 的页面不一定反映出来，所以用
  /// `router.state`（最上层路由的状态）。
  Uri _topUri(GoRouter router) {
    try {
      return router.state.uri;
    } on Object {
      return router.routeInformationProvider.value.uri;
    }
  }

  // 报告只使用路由模板，避免把路径中的服务商 ID、域名等写入磁盘。
  String? _perfRoute(GoRouter router) {
    if (router.routerDelegate.currentConfiguration.isEmpty) return null;
    final state = router.state;
    return state.error == null ? state.fullPath : null;
  }

  bool _isDevTools(Uri uri) => uri.path == AppRouter.devToolsPath;

  /// 悬浮按钮：不在开发者工具 → 打开；在开发者工具 → 回到打开前的页面。
  Future<void> _toggleDevTools(GoRouter router) async {
    if (_devToolsNavigating) return;
    _devToolsNavigating = true;
    try {
      // 收起键盘，关掉当前页面上的弹窗 / 底部面板 / 菜单（它们不是路由页面，
      // 留着会挡在开发者工具上面，或者被下面的 pop 误关）。
      FocusManager.instance.primaryFocus?.unfocus();
      router.routerDelegate.navigatorKey.currentState?.popUntil(
        (route) => route is! PopupRoute,
      );
      if (_isDevTools(_topUri(router))) {
        if (router.canPop()) {
          router.pop();
        } else {
          // 直接从地址 / 冷启动进到开发者工具，下面没有页面：回到记下的页面。
          router.go(_lastNonDevToolsPath);
        }
      } else {
        _lastNonDevToolsPath = _topUri(router).toString();
        unawaited(router.push(AppRouter.devToolsPath));
      }
    } finally {
      // 等这一帧的页面切换开始后再允许下一次点击。
      await Future<void>.delayed(const Duration(milliseconds: 300));
      _devToolsNavigating = false;
    }
  }

  @override
  void initState() {
    super.initState();
    // Seed the global haptic service with the current config (defaults at
    // startup; the listener below pushes the hydrated value once Drift
    // resolves). Done here rather than in build so a toggle never rebuilds the
    // whole app.
    Haptics.instance.updateSettings(
      ref.read(appBehaviorSettingsProvider).hapticFeedback,
    );
    // Eagerly warm up the system TTS engine at app startup (matching kelivo's
    // ChangeNotifierProvider(create: (_) => TtsProvider()) in main.dart).
    // On MIUI devices binding takes several seconds; starting early ensures
    // the engine is ready by the time the user presses speak.
    ref.read(ttsControllerProvider);
    // 智能体 ↔ 内置浏览器交接桥：常驻监听控制权变化，用户在浏览器点「交回」
    // 后自动叫醒所属话题（页面不在前台时也要生效，所以在这里起）。
    ref.read(agentBrowserHandoffsProvider);
    // Instantiate the 刷新率 controller so the persisted preference is
    // re-asserted to the display on every launch (it does not survive process
    // death on the platform side).
    ref.read(displayRefreshRateControllerProvider);
    WidgetsBinding.instance.addObserver(this);
    if (WindowsDesktop.isSupported) {
      ref.listenManual(windowsActivityProvider, (_, activity) {
        unawaited(
          WindowsDesktop.setActivity(
            chats: activity.chats,
            agents: activity.agents,
            approvals: activity.approvals,
          ),
        );
      }, fireImmediately: true);
    }
    MobileBackgroundCoordinator.instance.batteryPromptRequests.addListener(
      _showBatteryPrompt,
    );
    // 终端后台保持运行（设置开关，默认关）：跟随会话池 busy 与设置变化。
    TerminalKeepAlive.instance.attach(
      ref.read(workspaceSessionPoolManagerProvider),
    );
    unawaited(
      MobileBackgroundCoordinator.instance.configure(
        ref.read(mobileBackgroundSettingsControllerProvider),
      ),
    );
  }

  /// 后台任务启动时发现未豁免电池优化：说明锁屏后 Doze 会断网，引导加白名单。
  Future<void> _showBatteryPrompt() async {
    final context = _router?.routerDelegate.navigatorKey.currentContext;
    if (context == null || !mounted) return;
    final coordinator = MobileBackgroundCoordinator.instance;
    final choice = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('允许后台不受电池优化限制'),
        content: const Text(
          '任务已在后台运行。但系统开启了电池优化：锁屏一段时间后手机进入省电'
          '休眠，会断开网络，任务会卡住或报网络错误。\n\n'
          '建议允许本应用「不受电池优化限制」；小米、OPPO、vivo、华为等手机还需'
          '在厂商设置里允许后台运行 / 自启动。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop('never'),
            child: const Text('不再提醒'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop('vendor'),
            child: const Text('厂商设置'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop('battery'),
            child: const Text('去允许'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    switch (choice) {
      case 'battery':
        unawaited(coordinator.requestPermission('battery'));
      case 'vendor':
        unawaited(coordinator.openSettings('autostart'));
      case 'never':
        ref
            .read(mobileBackgroundSettingsControllerProvider.notifier)
            .setBatteryPromptDismissed(true);
    }
  }

  Future<void> _openBackgroundConversation(String conversationId) async {
    final path = await ref.read(backgroundConversationOpenerProvider)(
      conversationId,
    );
    if (!mounted) return;
    _router?.go(path);
  }

  @override
  void dispose() {
    if (WindowsDesktop.isSupported) WindowsDesktop.setSettingsOpener(null);
    MobileBackgroundCoordinator.instance.batteryPromptRequests.removeListener(
      _showBatteryPrompt,
    );
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// 内存压力只释放可恢复的后台网页，避免关闭前台页面持有的共享管理器。
  @override
  void didHaveMemoryPressure() {
    unawaited(releaseBackgroundBrowserSessions());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) {
      unawaited(disposeSharedBrowserManager());
    }
  }

  @override
  Widget build(BuildContext context) {
    PerfMonitor.instance.mark(PerfMarker.appBuild);
    // Keep the global haptic service in sync with the persisted config without
    // rebuilding the whole app on every toggle.
    ref.listen(appBehaviorSettingsProvider, (_, next) {
      Haptics.instance.updateSettings(next.hapticFeedback);
    });

    // Start/stop the performance monitor as the 显示性能监控 flag flips (incl. the
    // hydrated value resolving from storage). Both calls are idempotent.
    ref.listen(perfMonitorControllerProvider, (_, next) {
      if (!next) {
        PerfMonitor.instance.stop();
        return;
      }
      PerfReportExporter.instance.start();
      final router = _router;
      if (router != null) {
        PerfMonitor.instance.setRoute(_perfRoute(router));
      }
    });
    final perfEnabled = ref.watch(perfMonitorControllerProvider);
    final devToolsButtonEnabled = ref.watch(devToolsButtonControllerProvider);
    final devToolsButtonPosition = ref.watch(devToolsButtonPositionProvider);

    final spec = ref.watch(themeControllerProvider);
    final mode = ref.watch(themeModeControllerProvider);
    final fontSize = ref.watch(fontSizeControllerProvider);
    // Mirror the original `fontScale = fontSize / 16`. Apply it as a uniform
    // text scale via `MediaQuery.textScaler` rather than the theme's
    // `fontSizeFactor`: the base text theme keeps some null `fontSize`s, and
    // `TextStyle.apply` asserts a non-1.0 factor is only used on a set size, so
    // scaling through the theme would crash off the default size.
    final textScale = fontSize / FontSizeController.defaultSize;
    final appFontFamily = ref.watch(appFontFamilyProvider);
    final lightTheme = AppTheme.light(spec, appFontFamily: appFontFamily);
    final darkTheme = AppTheme.dark(spec, appFontFamily: appFontFamily);
    ref.listen(mobileBackgroundSettingsControllerProvider, (_, next) {
      unawaited(
        MobileBackgroundCoordinator.instance.configure(
          next,
          overlayProgressColor: lightTheme.colorScheme.primary,
        ),
      );
    });
    final themeMode = switch (mode) {
      AppThemeMode.system => ThemeMode.system,
      AppThemeMode.light => ThemeMode.light,
      AppThemeMode.dark => ThemeMode.dark,
    };

    // Resolve the persisted first-time-user gate before building the router so
    // we land on the right page without flashing the welcome page (mirrors the
    // web's loading gate). On error, default to the chat home like the web did.
    final onboarding = ref.watch(onboardingControllerProvider);
    // 主界面模式（聊天/智能体）同样在建路由前解析：退出前在智能体模式，
    // 冷启动就直接落 /agent（welcome 优先）。
    final mainMode = ref.watch(appMainModeControllerProvider);
    final settled =
        (onboarding.hasValue || onboarding.hasError) &&
        (mainMode.hasValue || mainMode.hasError);
    if (_router == null && settled) {
      _router = AppRouter.create(
        startAtWelcome: onboarding.value ?? false,
        startAtAgent: mainMode.value == AppMainMode.agent,
      );
      final router = _router!;
      if (WindowsDesktop.isSupported) {
        WindowsDesktop.setSettingsOpener(() {
          if (_topUri(router).path != AppRouter.backgroundExecutionPath) {
            unawaited(router.push(AppRouter.backgroundExecutionPath));
          }
        });
      }
      // Feed the active route to the performance monitor so jank events can be
      // attributed to a screen (e.g. "/chat"). Only the context is updated
      // while the monitor is stopped, so this is harmless when the overlay is off.
      void report() => PerfMonitor.instance.setRoute(_perfRoute(router));

      // 监听路由委托：返回上一页时 routeInformationProvider 不会更新。
      router.routerDelegate.addListener(report);
      report();
      MobileBackgroundCoordinator.instance.setConversationOpener(
        (id) => unawaited(_openBackgroundConversation(id)),
      );
    }
    final router = _router;
    if (router == null) {
      // First-frame splash while the flag resolves: a themed blank surface, no
      // spinner flash (the read settles within a frame on a real store).
      return MaterialApp(
        title: 'Aetherlink',
        theme: lightTheme,
        darkTheme: darkTheme,
        themeMode: themeMode,
        debugShowCheckedModeBanner: false,
        home: const Scaffold(),
      );
    }
    return MaterialApp.router(
      title: 'Aetherlink',
      theme: lightTheme,
      darkTheme: darkTheme,
      scrollBehavior: const ScrollBehavior().copyWith(overscroll: false),
      themeMode: themeMode,
      routerConfig: router,
      builder: (context, child) {
        // Keep the system bars transparent with no contrast scrim, and flip the
        // icon brightness with the active theme so the status / navigation bar
        // glyphs stay legible. Mirrors kelivo's app-wide AnnotatedRegion.
        final isDark = Theme.of(context).brightness == Brightness.dark;
        final overlay = SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
          statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
          systemNavigationBarColor: Colors.transparent,
          systemNavigationBarDividerColor: Colors.transparent,
          systemNavigationBarIconBrightness: isDark
              ? Brightness.light
              : Brightness.dark,
          systemNavigationBarContrastEnforced: false,
        );
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: overlay,
          child: ImeEditingPanelSupport(
            child: MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(textScale)),
              // `MaterialApp.builder` 不会因为页面切换而重新执行，必须监听路由
              // 委托，否则按钮颜色、宠物悬浮窗的显隐都停在旧页面的状态。
              child: ListenableBuilder(
                listenable: router.routerDelegate,
                builder: (context, _) {
                  final currentUri = _topUri(router);
                  final currentPath = currentUri.path;
                  final onDevTools = _isDevTools(currentUri);
                  // 记下最近一个非开发者工具页面（含参数），直接从别处进到开发
                  // 者工具、下面又没有页面可退时回到这里。
                  if (!onDevTools) _lastNonDevToolsPath = currentUri.toString();
                  final buddyOverlayEnabled = ref
                      .watch(buddyOverlayControllerProvider)
                      .enabled;
                  return BuddyFloatingPetHost(
                    // 宠物页本身隐藏悬浮窗，避免两只重影。
                    visible: buddyOverlayEnabled &&
                        currentPath != AppRouter.buddyPath,
                    onOpenPage: () => router.push(AppRouter.buddyPath),
                    child: DevToolsFloatingButtonHost(
                      enabled: devToolsButtonEnabled,
                      active: onDevTools,
                      initialPosition: devToolsButtonPosition,
                      onDragChanged: (dragging) => dragging
                          ? _devToolsDrag.start(PerfAction.devToolsDrag)
                          : _devToolsDrag.end(),
                      onPositionChanged: (pos) => ref
                          .read(devToolsButtonPositionProvider.notifier)
                          .set(pos),
                      // 点一下打开开发者工具，再点一下回到打开前的页面。
                      onPressed: () => unawaited(_toggleDevTools(router)),
                      child: PerfOverlayHost(
                        enabled: perfEnabled,
                        onExport: PerfReportExporter.instance.exportAndShare,
                        onBaseline: PerfReportExporter.instance.updateBaseline,
                        child: child ?? const SizedBox.shrink(),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }
}
