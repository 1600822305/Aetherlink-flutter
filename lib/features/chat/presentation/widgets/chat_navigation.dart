import 'dart:async';
import 'dart:math' as math;

import 'package:aetherlink_perf/aetherlink_perf.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/chat/application/sidebar/sidebar_settings_controller.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/sidebar_settings.dart';
import 'package:aetherlink_flutter/shared/utils/haptics.dart';
import 'package:aetherlink_flutter/shared/widgets/paint_cache.dart';

/// A navigation command executed by the message list state (which owns the
/// scroll + observer controllers).
enum ChatNavigationAction { top, prevMessage, nextMessage, bottom }

typedef ChatNavigationHandler = void Function(ChatNavigationAction action);

ChatNavigationHandler? _handler;

/// Registry bridging the floating panel to the message list, the same pattern
/// as the web `scrollControllerRegistry`: `_MessageListViewState` registers its
/// executor on mount and the panel invokes it directly — no provider event bus,
/// so repeated identical actions can never be deduplicated away.
void registerChatNavigationHandler(ChatNavigationHandler handler) =>
    _handler = handler;

void unregisterChatNavigationHandler(ChatNavigationHandler handler) {
  if (identical(_handler, handler)) _handler = null;
}

/// 对话导航 (设置 tab 常规设置 → [SidebarSettings.messageNavigation])：the port
/// of the web `ChatNavigation.tsx`, with the panel styling informed by
/// rikkahub's `MessageJumper`.
///
/// When set to 上下按钮, an indicator pulses briefly on the right edge at the
/// vertical center of the visible message area (above the keyboard, tracked
/// via [bottomInset]); tapping it or swiping it left reveals a floating
/// vertical panel with 滚动显示开关 / 回到顶部 / 上一条消息 / 下一条消息 /
/// 回到底部 buttons. With 滚动时显示导航 on, the same panel also slides in
/// while the list is scrolling (rikkahub's `isRecentScroll` behaviour). Either
/// way it is one panel with one style; it auto-hides after the web original's
/// 1.5s idle timer. Renders nothing when set to 不显示.
class ChatNavigationOverlay extends ConsumerWidget {
  const ChatNavigationOverlay({
    super.key,
    required this.isScrolling,
    this.bottomInset = 0,
    this.keyboardVisible = false,
  });

  /// Live scroll activity of the message list (driven by the chat page's
  /// [NotificationListener]); used for 滚动时显示导航.
  final ValueListenable<bool> isScrolling;

  /// Height covered by the composer + keyboard, so the overlay centers within
  /// the actually-visible message area (web: keyboard-aware `top` position).
  final double bottomInset;

  /// Shrinks the panel slightly while the keyboard is up (web: `scale: 0.85`).
  final bool keyboardVisible;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(
      sidebarSettingsControllerProvider.select((s) => s.messageNavigation),
    );
    if (mode == MessageNavigation.none) return const SizedBox.shrink();

    final showOnScroll = ref.watch(
      sidebarSettingsControllerProvider.select((s) => s.showNavigationOnScroll),
    );
    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: Align(
        alignment: Alignment.centerRight,
        child: _ChatNavigation(
          isScrolling: isScrolling,
          keyboardVisible: keyboardVisible,
          showOnScroll: showOnScroll,
          onToggleShowOnScroll: () => ref
              .read(sidebarSettingsControllerProvider.notifier)
              .setShowNavigationOnScroll(!showOnScroll),
        ),
      ),
    );
  }
}

class _ChatNavigation extends StatefulWidget {
  const _ChatNavigation({
    required this.isScrolling,
    required this.keyboardVisible,
    required this.showOnScroll,
    required this.onToggleShowOnScroll,
  });

  final ValueListenable<bool> isScrolling;
  final bool keyboardVisible;
  final bool showOnScroll;
  final VoidCallback onToggleShowOnScroll;

  @override
  State<_ChatNavigation> createState() => _ChatNavigationState();
}

class _ChatNavigationState extends State<_ChatNavigation>
    with WidgetsBindingObserver {
  bool _isPanelVisible = false;
  Timer? _hideTimer;

  // 只在入口出现时提示，避免用户静止阅读时持续出帧。
  static const _kPulseInterval = Duration(milliseconds: 100);
  static const _kStepsPerCycle = 40;
  static const _kTotalSteps = 2 * _kStepsPerCycle;
  static const _kRestOpacity = 0.5;
  final _opacity = ValueNotifier(_kRestOpacity);
  late final _pulseOpacity = Animation<double>.fromValueListenable(_opacity);
  ValueListenable<bool>? _pauseAnimations;
  Timer? _pulseTimer;
  int _pulseStep = 0;
  bool _canPulse = false;

  @override
  void initState() {
    super.initState();
    _isPanelVisible = widget.showOnScroll && widget.isScrolling.value;
    WidgetsBinding.instance.addObserver(this);
    widget.isScrolling.addListener(_onScrollActivity);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final pause = PaintCache.animationPauseOf(context);
    if (!identical(pause, _pauseAnimations)) {
      _pauseAnimations?.removeListener(_onPauseChanged);
      _pauseAnimations = pause;
      pause?.addListener(_onPauseChanged);
    }
    final isReducedMotion = MediaQuery.disableAnimationsOf(context);
    _canPulse =
        !isReducedMotion &&
        TickerMode.valuesOf(context).enabled &&
        ModalRoute.isCurrentOf(context) != false;
    if (isReducedMotion) {
      _pulseStep = 0;
      _opacity.value = _kRestOpacity;
    }
    _syncPulse();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => _syncPulse();

  @override
  void didUpdateWidget(covariant _ChatNavigation oldWidget) {
    super.didUpdateWidget(oldWidget);
    final hasNewScrollSource = !identical(
      oldWidget.isScrolling,
      widget.isScrolling,
    );
    if (hasNewScrollSource) {
      oldWidget.isScrolling.removeListener(_onScrollActivity);
      widget.isScrolling.addListener(_onScrollActivity);
    }
    if (hasNewScrollSource || oldWidget.showOnScroll != widget.showOnScroll) {
      if (widget.showOnScroll && widget.isScrolling.value) {
        _hideTimer?.cancel();
        _isPanelVisible = true;
      } else if (_isPanelVisible && !(_hideTimer?.isActive ?? false)) {
        _resetHideTimer();
      }
      _syncPulse();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pauseAnimations?.removeListener(_onPauseChanged);
    widget.isScrolling.removeListener(_onScrollActivity);
    _hideTimer?.cancel();
    _pulseTimer?.cancel();
    _opacity.dispose();
    super.dispose();
  }

  void _onPauseChanged() {
    // 收起抽屉后，已静止的入口只再提示一轮。
    if (_pauseAnimations?.value == false && _pulseStep == _kTotalSteps) {
      _pulseStep = _kStepsPerCycle;
    }
    _syncPulse();
  }

  void _syncPulse() {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (!_canPulse ||
        _isPanelVisible ||
        widget.isScrolling.value ||
        _pauseAnimations?.value == true ||
        (lifecycle != null && lifecycle != AppLifecycleState.resumed) ||
        _pulseStep >= _kTotalSteps) {
      _pulseTimer?.cancel();
      _pulseTimer = null;
      return;
    }
    _pulseTimer ??= Timer.periodic(_kPulseInterval, _stepPulse);
  }

  void _stepPulse(Timer timer) {
    _pulseStep++;
    PerfMonitor.instance.mark(PerfMarker.navigationPulse);
    final phase = (_pulseStep % _kStepsPerCycle) / _kStepsPerCycle;
    _opacity.value = _kRestOpacity + 0.2 * math.sin(2 * math.pi * phase);
    if (_pulseStep == _kTotalSteps) {
      timer.cancel();
      _pulseTimer = null;
    }
  }

  /// 滚动时显示导航：panel shows while the list scrolls and hides 1s after it
  /// stops (web: throttled scroll listener + 1s hide timer).
  void _onScrollActivity() {
    if (!mounted) return;
    if (widget.showOnScroll && widget.isScrolling.value) {
      _hideTimer?.cancel();
      if (!_isPanelVisible) setState(() => _isPanelVisible = true);
    } else if (widget.showOnScroll && _isPanelVisible) {
      _resetHideTimer(const Duration(seconds: 1));
    }
    _syncPulse();
  }

  void _show() {
    Haptics.instance.onNavigation();
    setState(() => _isPanelVisible = true);
    _syncPulse();
    _resetHideTimer();
  }

  void _resetHideTimer([Duration delay = const Duration(milliseconds: 1500)]) {
    _hideTimer?.cancel();
    _hideTimer = Timer(delay, () {
      if (!mounted) return;
      setState(() => _isPanelVisible = false);
      _syncPulse();
    });
  }

  void _dispatch(ChatNavigationAction action) {
    Haptics.instance.onNavigation();
    _resetHideTimer();
    _handler?.call(action);
  }

  void _toggleScrollNavigation() {
    Haptics.instance.onNavigation();
    _resetHideTimer();
    widget.onToggleShowOnScroll();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 300),
      switchInCurve: Curves.easeOut,
      switchOutCurve: Curves.easeIn,
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: animation,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0.35, 0),
            end: Offset.zero,
          ).animate(animation),
          child: child,
        ),
      ),
      child: _isPanelVisible
          ? Padding(
              key: const ValueKey('panel'),
              padding: const EdgeInsets.only(right: 8),
              child: AnimatedScale(
                scale: widget.keyboardVisible ? 0.85 : 1,
                duration: const Duration(milliseconds: 200),
                child: _NavigationPanel(
                  onAction: _dispatch,
                  showOnScroll: widget.showOnScroll,
                  onToggleShowOnScroll: _toggleScrollNavigation,
                ),
              ),
            )
          : _PulseIndicator(
              key: const ValueKey('indicator'),
              opacity: _pulseOpacity,
              compact: widget.keyboardVisible,
              onReveal: _show,
            ),
    );
  }
}

/// The slim breathing strip on the right edge with a generous invisible hit
/// area, so the tap / left-swipe reveal is easy to trigger.
class _PulseIndicator extends StatefulWidget {
  const _PulseIndicator({
    super.key,
    required this.opacity,
    required this.compact,
    required this.onReveal,
  });

  final Animation<double> opacity;

  /// Shorter strip while the keyboard is up (web: height 60 vs 100).
  final bool compact;

  final VoidCallback onReveal;

  @override
  State<_PulseIndicator> createState() => _PulseIndicatorState();
}

class _PulseIndicatorState extends State<_PulseIndicator> {
  final _perf = PerfActionTracker();
  double _dragDx = 0;

  @override
  void dispose() {
    _perf.end(cancelled: true);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      button: true,
      label: '显示对话导航',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onReveal,
        // 左滑触发对齐 web（累计滑动 ≥50px 即可，不要求甩动手速）；web 版
        // 还接受快速轻扫，所以松手时速度够快也触发。
        onHorizontalDragStart: (_) {
          _perf.start(PerfAction.navigationDrag);
          _dragDx = 0;
        },
        onHorizontalDragCancel: () => _perf.end(cancelled: true),
        onHorizontalDragUpdate: (details) {
          _dragDx += details.delta.dx;
          if (_dragDx <= -50) {
            _dragDx = 0;
            widget.onReveal();
          }
        },
        onHorizontalDragEnd: (details) {
          _perf.end();
          if ((details.primaryVelocity ?? 0) < -100) widget.onReveal();
        },
        child: SizedBox(
          width: 56,
          height: 160,
          child: Align(
            alignment: Alignment.centerRight,
            child: FadeTransition(
              opacity: widget.opacity,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                width: 5,
                height: widget.compact ? 60 : 100,
                decoration: BoxDecoration(
                  color: theme.colorScheme.primary,
                  borderRadius: const BorderRadius.horizontal(
                    left: Radius.circular(4),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The floating vertical button column: 滚动显示开关 / 回到顶部 / 上一条 /
/// 下一条 / 回到底部 (the web original's five buttons).
class _NavigationPanel extends StatelessWidget {
  const _NavigationPanel({
    required this.onAction,
    required this.showOnScroll,
    required this.onToggleShowOnScroll,
  });

  final ValueChanged<ChatNavigationAction> onAction;

  /// Highlights the 滚动显示 toggle when 滚动时显示导航 is on.
  final bool showOnScroll;
  final VoidCallback onToggleShowOnScroll;

  static const List<(ChatNavigationAction, IconData, String)> _buttons = [
    (ChatNavigationAction.top, LucideIcons.arrowUp, '回到顶部'),
    (ChatNavigationAction.prevMessage, LucideIcons.chevronUp, '上一条消息'),
    (ChatNavigationAction.nextMessage, LucideIcons.chevronDown, '下一条消息'),
    (ChatNavigationAction.bottom, LucideIcons.arrowDown, '回到底部'),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    const radius = 10.0;
    return Material(
      elevation: 6,
      borderRadius: BorderRadius.circular(radius),
      color: theme.colorScheme.surfaceContainerHigh.withValues(alpha: 0.92),
      shadowColor: theme.shadowColor.withValues(alpha: 0.3),
      clipBehavior: Clip.antiAlias,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(color: theme.dividerColor),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _PanelButton(
              icon: LucideIcons.scroll,
              tooltip: showOnScroll ? '滚动时显示导航：已开启' : '滚动时显示导航：已关闭',
              selected: showOnScroll,
              onTap: onToggleShowOnScroll,
            ),
            for (final (action, icon, tooltip) in _buttons)
              _PanelButton(
                icon: icon,
                tooltip: tooltip,
                onTap: () => onAction(action),
              ),
          ],
        ),
      ),
    );
  }
}

class _PanelButton extends StatelessWidget {
  const _PanelButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.selected,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  /// Non-null for toggle buttons: highlights when on, dims the icon when off
  /// (web: `bgcolor: action.selected` + `opacity: 0.5`).
  final bool? selected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      button: true,
      label: tooltip,
      child: Tooltip(
        message: tooltip,
        child: InkWell(
          onTap: onTap,
          child: Ink(
            color: (selected ?? false)
                ? theme.colorScheme.primary.withValues(alpha: 0.12)
                : null,
            child: Padding(
              padding: const EdgeInsets.all(9),
              child: Icon(
                icon,
                size: 19,
                color: theme.colorScheme.onSurface.withValues(
                  alpha: selected == false ? 0.5 : 1,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
