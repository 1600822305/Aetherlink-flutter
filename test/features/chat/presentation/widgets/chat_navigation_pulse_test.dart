import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/chat/application/sidebar/sidebar_settings_controller.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/sidebar_settings.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/chat_navigation.dart';
import 'package:aetherlink_flutter/shared/widgets/paint_cache.dart';
import 'package:aetherlink_flutter/shared/widgets/sidebar_host.dart';

void main() {
  late ValueNotifier<bool> sliding;
  late ValueNotifier<bool> covered;
  late ValueNotifier<bool> scrolling;

  Future<void> open(
    WidgetTester tester, {
    bool disableAnimations = false,
    bool showOnScroll = false,
    bool withSidebar = false,
  }) async {
    sliding = ValueNotifier(false);
    covered = ValueNotifier(false);
    scrolling = ValueNotifier(false);
    addTearDown(sliding.dispose);
    addTearDown(covered.dispose);
    addTearDown(scrolling.dispose);
    final navigation = ChatNavigationOverlay(isScrolling: scrolling);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sidebarSettingsControllerProvider.overrideWithBuild(
            (ref, notifier) => SidebarSettings(
              messageNavigation: MessageNavigation.buttons,
              showNavigationOnScroll: showOnScroll,
            ),
          ),
        ],
        child: MaterialApp(
          home: ValueListenableBuilder(
            valueListenable: covered,
            builder: (context, value, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(disableAnimations: disableAnimations),
              child: TickerMode(enabled: !value, child: child!),
            ),
            child: withSidebar
                ? SidebarHost(
                    displayMode: SidebarDisplayMode.floating,
                    drawer: const SizedBox.expand(),
                    child: navigation,
                  )
                : PaintCache(active: sliding, child: navigation),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
  }

  final indicator = find.byKey(const ValueKey('indicator'));
  final panel = find.byKey(const ValueKey('panel'));

  double opacity(WidgetTester tester) => tester
      .widget<FadeTransition>(
        find.descendant(of: indicator, matching: find.byType(FadeTransition)),
      )
      .opacity
      .value;

  /// 每 8 毫秒看一次（相当于 120Hz 屏幕），返回透明度变了几次、有过哪些值。
  Future<({int changes, Set<double> values})> watch(
    WidgetTester tester,
    int ms,
  ) async {
    var changes = 0;
    var last = opacity(tester);
    final values = {last};
    for (var t = 0; t < ms; t += 8) {
      await tester.pump(const Duration(milliseconds: 8));
      expect(tester.binding.transientCallbackCount, 0, reason: '不该有逐帧动画');
      final now = opacity(tester);
      if (now != last) changes++;
      values.add(last = now);
    }
    return (changes: changes, values: values);
  }

  testWidgets('每秒最多十步，两轮后保持半透明，滚动和页面重现不会重新播放', (tester) async {
    await open(tester);
    final seen = await watch(tester, 8000);
    expect(seen.changes, 76); // open 已经过了 400ms。
    expect(seen.values.reduce((a, b) => a < b ? a : b), closeTo(0.3, 0.02));
    expect(seen.values.reduce((a, b) => a > b ? a : b), closeTo(0.7, 0.02));
    expect(opacity(tester), 0.5);
    scrolling.value = true;
    covered.value = true;
    await tester.pump();
    scrolling.value = false;
    covered.value = false;
    await tester.pump();
    expect((await watch(tester, 1200)).changes, 0);
  });

  testWidgets('侧栏滑动时停住，滑完接着呼吸', (tester) async {
    await open(tester);
    await watch(tester, 1000);
    sliding.value = true;
    await tester.pump();
    expect((await watch(tester, 1000)).changes, 0);
    sliding.value = false;
    await tester.pump();
    expect((await watch(tester, 1000)).values.length, greaterThan(5));
  });

  testWidgets('被别的页面盖住时完全不画，回来后继续', (tester) async {
    await open(tester);
    covered.value = true;
    await tester.pump(const Duration(milliseconds: 200));
    expect((await watch(tester, 1000)).changes, 0);
    covered.value = false;
    await tester.pump();
    expect((await watch(tester, 1000)).values.length, greaterThan(5));
  });

  testWidgets('悬浮侧栏完全打开后仍暂停，收起后只再提示一轮', (tester) async {
    await open(tester, withSidebar: true);
    final host = SidebarScope.of(tester.element(indicator));
    host.openSidebar();
    await tester.pumpAndSettle();
    expect(host.isSidebarOpen, isTrue);
    expect((await watch(tester, 1000)).changes, 0);
    host.closeSidebar();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 9));
    expect(opacity(tester), 0.5);

    host.openSidebar();
    await tester.pumpAndSettle();
    host.closeSidebar();
    await tester.pumpAndSettle();
    expect((await watch(tester, 1000)).changes, greaterThan(5));
    await tester.pump(const Duration(seconds: 3));
    expect(opacity(tester), 0.5);
    expect((await watch(tester, 1000)).changes, 0);
  });

  testWidgets('宽屏常驻侧栏不遮挡呼吸灯', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 800);
    addTearDown(tester.view.reset);
    await open(tester, withSidebar: true);
    expect(SidebarScope.of(tester.element(indicator)).isDocked, isTrue);
    expect((await watch(tester, 1000)).changes, greaterThan(5));
  });

  testWidgets('滚动与后台暂停叠加，全部解除后才继续', (tester) async {
    await open(tester);
    scrolling.value = true;
    expect((await watch(tester, 500)).changes, 0);
    tester.binding
      ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
      ..handleAppLifecycleStateChanged(AppLifecycleState.hidden)
      ..handleAppLifecycleStateChanged(AppLifecycleState.paused);
    try {
      scrolling.value = false;
      expect((await watch(tester, 500)).changes, 0);
    } finally {
      tester.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.hidden)
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }
    expect((await watch(tester, 1000)).changes, greaterThan(5));
  });

  testWidgets('系统关闭动画时保持静态，点击和左滑仍可展开导航', (tester) async {
    await open(tester, disableAnimations: true);
    expect(opacity(tester), 0.5);
    expect((await watch(tester, 1000)).changes, 0);
    await tester.tap(indicator);
    await tester.pumpAndSettle();
    expect(panel, findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    await tester.drag(indicator, const Offset(-100, 0));
    await tester.pumpAndSettle();
    expect(panel, findsOneWidget);
  });

  testWidgets('滚动自动导航仍可展开，收起后回到静态入口', (tester) async {
    await open(tester, showOnScroll: true);
    await tester.pump(const Duration(seconds: 8));
    scrolling.value = true;
    await tester.pumpAndSettle();
    expect(panel, findsOneWidget);
    scrolling.value = false;
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(opacity(tester), 0.5);
    expect((await watch(tester, 1000)).changes, 0);
  });
}
