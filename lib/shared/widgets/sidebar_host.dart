/// Responsive sidebar host shared by main shells (chat & agent).
///
/// * Narrow viewports support overlay, push and floating drawers.
/// * Wide viewports (`width >= kSidebarMobileBreakpoint`, tablets & desktops):
///   renders a docked side-by-side split layout with the sidebar visible by
///   default, collapsible via [SidebarController.toggleSidebar], and resizable
///   by dragging the divider between the sidebar and the main content.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:aetherlink_perf/aetherlink_perf.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';

import 'package:aetherlink_flutter/shared/domain/sidebar_display_mode.dart';
import 'package:aetherlink_flutter/shared/widgets/floating_sidebar_layout.dart';
import 'package:aetherlink_flutter/shared/widgets/paint_cache.dart';

export 'package:aetherlink_flutter/shared/domain/sidebar_display_mode.dart';

/// 侧边栏宽度下限 (px)。
const double kSidebarWidthMin = 280;

/// 侧边栏宽度上限 (px)。
const double kSidebarWidthMax = 800;

/// 移动端抽屉宽度上限 (px)。
const double kSidebarMobileMax = 400;

/// 宽屏并排模式下预留给主内容区的最小宽度 (px)。
const double kSidebarViewportSafeMargin = 420;

/// 窄屏抽屉与宽屏常驻分栏的切换断点 (px)。
const double kSidebarMobileBreakpoint = 900;

/// 宽度快捷预设，弹窗里会自动过滤掉超过当前安全上限的项。
const List<double> kSidebarWidthPresets = [280, 340, 400, 500, 600];

/// 当前视口宽度是否进入宽屏并排分栏模式（桌面端 / 平板横屏）。
bool isWideSidebarLayout(double screenWidth) =>
    screenWidth >= kSidebarMobileBreakpoint;

/// 计算当前屏宽 [screenWidth] 允许的侧边栏最大宽度。
///
/// 窄屏抽屉限制在 [kSidebarMobileMax] 且右侧保留至少 48px 遮罩点击区；
/// 宽屏分栏为主内容区预留 [kSidebarViewportSafeMargin]。
double safeMaxSidebarWidth(double screenWidth) {
  if (!isWideSidebarLayout(screenWidth)) {
    final mobileLimit = math.min(kSidebarMobileMax, screenWidth - 48);
    return math.max(kSidebarWidthMin, mobileLimit);
  }
  final viewportLimit = screenWidth - kSidebarViewportSafeMargin;
  return math.max(kSidebarWidthMin, math.min(kSidebarWidthMax, viewportLimit));
}

double defaultFloatingSidebarWidth(double screenWidth) =>
    math.min(screenWidth * 0.8, 326.0);

/// 预览与实际布局共享同一范围。小屏也要给收起手势留出空间。
(double, double) sidebarWidthBounds(
  double screenWidth,
  SidebarDisplayMode mode,
) {
  final max = safeMaxSidebarWidth(screenWidth);
  if (mode != SidebarDisplayMode.floating || isWideSidebarLayout(screenWidth)) {
    return (kSidebarWidthMin, max);
  }
  // 居中缩放后，卡片左边缘还会额外右移半个缩放差。
  final inset = screenWidth * FloatingSidebarLayout.kScaleDelta / 2;
  final automatic = defaultFloatingSidebarWidth(screenWidth);
  return (
    math.min(kSidebarWidthMin, automatic),
    math.max(automatic, math.min(max, screenWidth - inset - 48)),
  );
}

/// The open/close surface a [SidebarHost] exposes to its descendants via
/// [SidebarScope].
abstract class SidebarController {
  /// Opens or expands the sidebar.
  void openSidebar();

  /// Closes or collapses the sidebar.
  void closeSidebar();

  /// Opens when closed/collapsed, closes when open/expanded.
  void toggleSidebar();

  /// Closes the sidebar only when currently hosted as a narrow-screen drawer;
  /// no-op in wide-screen docked split mode.
  void closeIfDrawer();

  /// Whether the sidebar is currently open / expanded.
  bool get isSidebarOpen;

  /// Whether the host is currently in wide-screen docked split mode.
  bool get isDocked;
}

enum SidebarAspect { layout, menu }

/// Exposes the host's [SidebarController] and current layout snapshot
/// ([isDocked], [isSidebarOpen]) to descendants (top bar + sidebar).
class SidebarScope extends InheritedModel<SidebarAspect> {
  const SidebarScope({
    required this.controller,
    required this.displayMode,
    required this.isDocked,
    required this.isSidebarOpen,
    required super.child,
    super.key,
  });

  final SidebarController controller;
  final SidebarDisplayMode displayMode;
  final bool isDocked;
  final bool isSidebarOpen;

  /// Reads the controller without subscribing the caller to rebuilds.
  static SidebarController of(BuildContext context) {
    final scope = context.getInheritedWidgetOfExactType<SidebarScope>();
    assert(scope != null, 'SidebarScope.of() called without a SidebarHost.');
    return scope!.controller;
  }

  /// Reads the controller without subscribing, returning `null` if absent.
  static SidebarController? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<SidebarScope>()?.controller;

  /// 不指定 aspect 时仍订阅完整状态，包括窄屏抽屉的开合。
  static SidebarScope? watch(BuildContext context, {SidebarAspect? aspect}) =>
      context.dependOnInheritedWidgetOfExactType<SidebarScope>(aspect: aspect);

  bool _layoutChanged(SidebarScope old) =>
      controller != old.controller ||
      displayMode != old.displayMode ||
      isDocked != old.isDocked;

  @override
  bool updateShouldNotify(SidebarScope oldWidget) =>
      _layoutChanged(oldWidget) || isSidebarOpen != oldWidget.isSidebarOpen;

  @override
  bool updateShouldNotifyDependent(
    SidebarScope oldWidget,
    Set<SidebarAspect> dependencies,
  ) =>
      _layoutChanged(oldWidget) ||
      // 只有常驻模式的菜单图标和提示随开合变化。
      (isDocked && dependencies.contains(SidebarAspect.menu));
}

/// 放在横向分页的第一页内部，子控件仍优先处理代码块等局部横滑。
class SidebarSwipeRegion extends StatelessWidget {
  const SidebarSwipeRegion({
    required this.child,
    required this.canStart,
    super.key,
  });

  final Widget child;
  final bool Function() canStart;

  @override
  Widget build(BuildContext context) {
    final scope = SidebarScope.watch(context, aspect: SidebarAspect.layout);
    final host = scope?.controller;
    final settings = MediaQuery.gestureSettingsOf(context);
    return RawGestureDetector(
      behavior: HitTestBehavior.translucent,
      excludeFromSemantics: true,
      gestures: {
        if (host is _SidebarHostState && !host.isDocked)
          _SidebarOpenDrag:
              GestureRecognizerFactoryWithHandlers<_SidebarOpenDrag>(
                _SidebarOpenDrag.new,
                (drag) {
                  drag
                    ..gestureSettings = settings
                    ..dragStartBehavior = DragStartBehavior.down
                    ..onlyAcceptDragOnThreshold = true
                    ..onStart = host._onDragStart
                    ..onUpdate = host._onDragUpdate
                    ..onEnd = host._onDragEnd
                    ..onCancel = host._onDragCancel
                    ..canStart = (event) =>
                        canStart() &&
                        (host.widget.displayMode !=
                                SidebarDisplayMode.overlay ||
                            event.position.dx <
                                _SidebarHostState._edgeDragWidth);
                },
              ),
      },
      child: child,
    );
  }
}

class _SidebarOpenDrag extends HorizontalDragGestureRecognizer {
  late bool Function(PointerEvent) canStart;

  @override
  bool isPointerAllowed(PointerEvent event) =>
      canStart(event) && super.isPointerAllowed(event);

  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind kind,
    double? slop,
  ) =>
      globalDistanceMoved > 0 &&
      super.hasSufficientGlobalDistanceToAccept(kind, slop);
}

/// Responsive host for [child] (main page) and [drawer] (sidebar).
class SidebarHost extends StatefulWidget {
  const SidebarHost({
    required this.child,
    required this.drawer,
    this.width = 350,
    this.displayMode = SidebarDisplayMode.overlay,
    this.floatingWidth,
    this.dockedCollapsed = false,
    this.onDockedCollapsedChanged,
    this.onWidthPreview,
    this.onWidthCommit,
    this.onOpened,
    this.handleBackExit = false,
    this.hasScopedDragRegion = false,
    super.key,
  });

  /// Main content page (e.g. chat or agent [Scaffold]).
  final Widget child;

  /// Sidebar widget (e.g. `ChatSidebar` or `AgentSidebar`).
  final Widget drawer;

  /// Desired sidebar width (px), clamped to `[kSidebarWidthMin, safeMax]`.
  final double width;

  final SidebarDisplayMode displayMode;

  /// null 表示悬浮模式跟随窗口宽度。
  final double? floatingWidth;

  /// Persisted collapsed preference in wide-screen docked mode (`false` =
  /// visible by default).
  final bool dockedCollapsed;

  /// Called when the user collapses or expands the sidebar in docked mode.
  final ValueChanged<bool>? onDockedCollapsedChanged;

  /// Called continuously while dragging the docked resize divider.
  final ValueChanged<double>? onWidthPreview;

  /// Called when a docked resize drag completes.
  final ValueChanged<double>? onWidthCommit;

  /// Fired once each time the narrow-screen drawer crosses into the open state.
  final VoidCallback? onOpened;

  /// When true, back press on root handles IME dismiss and shows exit confirm
  /// dialog (used by the chat root).
  final bool handleBackExit;

  /// 将打开手势限定到 [SidebarSwipeRegion]，防止工作台禁用翻页时误开侧栏。
  final bool hasScopedDragRegion;

  @override
  State<SidebarHost> createState() => _SidebarHostState();
}

class _SidebarHostState extends State<SidebarHost>
    with SingleTickerProviderStateMixin
    implements SidebarController {
  static const double _edgeDragWidth = 24;
  static const double _minFlingVelocity = 365;
  static const double _floatingMinFlingVelocity = 326;
  static const double _flingVelocity = 1.5;
  static const double _maxScrimOpacity = 0.54;
  static const double _resizeHandleWidth = 8;
  static const Duration _dockedAnimDuration = Duration(milliseconds: 220);

  static final _floatingSpring = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 1400,
    ratio: 0.9,
  );
  static final _releaseSpring = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 700,
    ratio: 0.9,
  );
  // 布局预览会更换两层的父节点，保留输入草稿、滚动位置和侧栏 tab。
  final _contentKey = GlobalKey();
  final _drawerKey = GlobalKey();
  late final AnimationController _ac;
  bool _draggingDrawer = false;
  final _perf = PerfActionTracker();

  PerfSidebarMode get _perfMode => _isDocked
      ? PerfSidebarMode.docked
      : switch (widget.displayMode) {
          SidebarDisplayMode.floating => PerfSidebarMode.floating,
          SidebarDisplayMode.push => PerfSidebarMode.push,
          SidebarDisplayMode.overlay => PerfSidebarMode.overlay,
        };

  void _reportAnimation(AnimationStatus status) {
    if (!PerfMonitor.instance.isCollecting ||
        _draggingDrawer ||
        _draggingWidth != null) {
      return;
    }
    if (!_ac.isAnimating) {
      _perf.end();
    } else if (_isDocked) {
      _perf.start(PerfAction.sidebarToggle, mode: _perfMode);
    }
  }

  /// 悬浮模式停在半路（拖动、回弹）时，两层都改用画好的图来移动、缩放。
  final _sliding = ValueNotifier(false);
  // 抽屉完全展开时缓存已释放，主内容仍被遮挡。宽屏分栏不遮挡内容。
  final _pauseContentAnimations = ValueNotifier(false);

  // 弹簧越过端点后控制器仍会通知多帧。只去掉完全相同的画面，
  // 拖动状态仍参与比较，因为它决定工作台的横滑手势归属。
  final _floatingFrame = ValueNotifier((progress: 0.0, dragging: false));

  bool get _isFloating =>
      !_isDocked && widget.displayMode == SidebarDisplayMode.floating;

  bool _initialized = false;
  bool _isDocked = false;
  bool _targetDockedOpen = true;
  bool _userToggledDocked = false;

  double _drawerWidth = kSidebarWidthMin;
  double _maxWidth = kSidebarMobileMax;
  double? _draggingWidth;
  bool _hoveringDivider = false;

  bool _wasOpen = false;
  double _lastValue = 0;

  /// 收起的侧栏看不见，却要占打开页面那一帧的大半时间。等页面出来以后再建，
  /// 期间要打开就立刻补上。
  static const Duration _drawerBuildDelay = Duration(milliseconds: 500);
  bool _drawerNeeded = false;
  Timer? _drawerTimer;

  void _needDrawer() {
    _drawerTimer?.cancel();
    if (!_drawerNeeded) setState(() => _drawerNeeded = true);
  }

  @override
  void initState() {
    super.initState();
    _drawerTimer = Timer(_drawerBuildDelay, _needDrawer);
    _ac = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 250),
    );
    _ac.addListener(_onProgress);
    _ac.addStatusListener(_reportAnimation);
  }

  void _resolveWidth(double screenWidth) {
    final (min, max) = sidebarWidthBounds(screenWidth, widget.displayMode);
    _maxWidth = max;
    final desired = _isFloating
        ? widget.floatingWidth ?? defaultFloatingSidebarWidth(screenWidth)
        : _draggingWidth ?? widget.width;
    _drawerWidth = desired.clamp(min, max).toDouble();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final screenWidth = MediaQuery.sizeOf(context).width;
    final docked = isWideSidebarLayout(screenWidth);
    if (docked) _drawerNeeded = true;
    if (!_initialized) {
      _initialized = true;
      _isDocked = docked;
      _targetDockedOpen = !widget.dockedCollapsed;
      _ac.value = docked ? (_targetDockedOpen ? 1.0 : 0.0) : 0.0;
      _wasOpen = _ac.value > 0.5;
      _lastValue = _ac.value;
      return;
    }

    if (_isDocked != docked) {
      _isDocked = docked;
      _perf.end(cancelled: true);
      _draggingWidth = null;
      _draggingDrawer = false;
      _hoveringDivider = false;
      _ac.stop();
      if (docked) {
        _targetDockedOpen = !widget.dockedCollapsed;
        _ac.value = _targetDockedOpen ? 1.0 : 0.0;
      } else {
        _ac.value = 0.0;
      }
      _wasOpen = _ac.value > 0.5;
      _lastValue = _ac.value;
    }
  }

  @override
  void didUpdateWidget(covariant SidebarHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.displayMode != widget.displayMode) _perf.end(cancelled: true);
    if (oldWidget.displayMode != widget.displayMode && _draggingDrawer) {
      _draggingDrawer = false;
      _ac.value = _ac.value >= 0.5 ? 1 : 0;
    }
    if (oldWidget.dockedCollapsed != widget.dockedCollapsed && _isDocked) {
      final wantOpen = !widget.dockedCollapsed;
      if (wantOpen != _targetDockedOpen) {
        _targetDockedOpen = wantOpen;
        if (!_userToggledDocked) {
          _ac.value = wantOpen ? 1.0 : 0.0;
          _wasOpen = wantOpen;
          _lastValue = _ac.value;
        } else {
          _ac.animateTo(
            wantOpen ? 1.0 : 0.0,
            duration: _dockedAnimDuration,
            curve: Curves.easeOutCubic,
          );
        }
      }
    }
  }

  void _onProgress() {
    if (_ac.isAnimating) PerfMonitor.instance.mark(PerfMarker.sidebarTick);
    final v = _ac.value;
    if (v > 0) _needDrawer();
    if (!_isDocked) {
      if (_lastValue <= 0.01 && v > 0.01) _dismissKeyboard();
      final open = v > 0.5;
      if (open && !_wasOpen) widget.onOpened?.call();
      _wasOpen = open;
    } else {
      _wasOpen = v > 0.5;
    }
    _lastValue = v;
    _pauseContentAnimations.value = !_isDocked && v > 0;
    // 其他模式不缩放，字形能直接复用，实测缓存没有收益。键盘收起时输入栏
    // 逐帧下移，等它收完再缓存。
    _sliding.value =
        _isFloating &&
        v > 0 &&
        v < 1 &&
        View.of(context).viewInsets.bottom == 0;
    _floatingFrame.value = (progress: v, dragging: _draggingDrawer);
  }

  void _dismissKeyboard() {
    FocusManager.instance.primaryFocus?.unfocus();
    try {
      SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
    } catch (_) {}
  }

  @override
  void dispose() {
    _drawerTimer?.cancel();
    _perf.end(cancelled: true);
    _ac.removeStatusListener(_reportAnimation);
    _ac.removeListener(_onProgress);
    _ac.dispose();
    _sliding.dispose();
    _pauseContentAnimations.dispose();
    _floatingFrame.dispose();
    super.dispose();
  }

  // ── SidebarController ──────────────────────────────────────────────────────
  void _setDockedOpen(bool open) {
    final changed = _targetDockedOpen != open;
    _userToggledDocked = true;
    _targetDockedOpen = open;
    _ac.animateTo(
      open ? 1.0 : 0.0,
      duration: _dockedAnimDuration,
      curve: Curves.easeOutCubic,
    );
    if (changed || widget.dockedCollapsed == open) {
      widget.onDockedCollapsedChanged?.call(!open);
    }
  }

  void _settleDrawer(bool open, {double? releaseVelocity}) {
    if (releaseVelocity == null || _perf.isActive) {
      _perf.start(
        releaseVelocity == null
            ? PerfAction.sidebarToggle
            : PerfAction.sidebarSettle,
        mode: _perfMode,
      );
    }
    if (!_isFloating) {
      _ac.fling(velocity: open ? _flingVelocity : -_flingVelocity);
      if (!_ac.isAnimating) _perf.end();
      return;
    }
    final target = open ? 1.0 : 0.0;
    if (_ac.value == target || MediaQuery.disableAnimationsOf(context)) {
      _ac.value = target;
      _perf.end();
      return;
    }
    if (_perf.isActive) {
      PerfMonitor.instance.mark(
        open ? PerfMarker.sidebarTargetOpen : PerfMarker.sidebarTargetClosed,
      );
    }
    final simulation = SpringSimulation(
      releaseVelocity == null ? _floatingSpring : _releaseSpring,
      _ac.value,
      target,
      (releaseVelocity ?? 0) / math.max(_drawerWidth, 1.0),
      tolerance: const Tolerance(distance: 0.001, velocity: 0.05),
      snapToEnd: true,
    );
    if (open) {
      _ac.animateWith(simulation);
    } else {
      _ac.animateBackWith(simulation);
    }
  }

  @override
  void openSidebar() {
    if (_isDocked) {
      _setDockedOpen(true);
    } else {
      _settleDrawer(true);
    }
  }

  @override
  void closeSidebar() {
    if (_isDocked) {
      _setDockedOpen(false);
    } else {
      _settleDrawer(false);
    }
  }

  @override
  void toggleSidebar() {
    if (_isDocked) {
      _setDockedOpen(!_targetDockedOpen);
    } else {
      isSidebarOpen ? closeSidebar() : openSidebar();
    }
  }

  bool get _drawerVisible =>
      !_isDocked && (_isFloating ? _ac.value > 0 : isSidebarOpen);

  @override
  void closeIfDrawer() {
    if (_drawerVisible) {
      closeSidebar();
    }
  }

  @override
  bool get isSidebarOpen => _isDocked ? _targetDockedOpen : _ac.value > 0.5;

  @override
  bool get isDocked => _isDocked;

  // ── Back-button handling ───────────────────────────────────────────────────
  void _handleBackButton() {
    if (_drawerVisible) {
      closeSidebar();
      return;
    }
    if (!widget.handleBackExit) return;

    final focus = FocusManager.instance.primaryFocus;
    if (focus != null && _isFocusedOnEditable(focus)) {
      focus.unfocus();
      return;
    }

    _showExitConfirm();
  }

  static bool _isFocusedOnEditable(FocusNode node) {
    final ctx = node.context;
    if (ctx == null) return false;
    return ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  Future<void> _showExitConfirm() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认退出'),
        content: const Text('您确定要退出应用吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('退出'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      SystemNavigator.pop();
    }
  }

  // ── Narrow drawer drag handling ────────────────────────────────────────────
  void _onDragUpdate(DragUpdateDetails details) {
    if (!_draggingDrawer || _drawerWidth <= 0) return;
    _ac.value = (_ac.value + details.primaryDelta! / _drawerWidth).clamp(
      0.0,
      1.0,
    );
  }

  void _onDragStart(DragStartDetails details) {
    _perf.start(PerfAction.sidebarDrag, mode: _perfMode);
    _draggingDrawer = true;
    _ac.stop();
  }

  void _onDragCancel() {
    if (!_draggingDrawer) return;
    _draggingDrawer = false;
    _settleDrawer(_ac.value >= 0.5, releaseVelocity: 0);
  }

  void _onDragEnd(DragEndDetails details) {
    if (!_draggingDrawer) return;
    _draggingDrawer = false;
    final velocity = details.primaryVelocity ?? 0.0;
    final bool open;
    final threshold = _isFloating
        ? _floatingMinFlingVelocity
        : _minFlingVelocity;
    if (velocity.abs() >= threshold) {
      open = velocity > 0;
    } else {
      open = _ac.value >= 0.5;
    }
    _settleDrawer(open, releaseVelocity: velocity);
  }

  // ── Wide docked divider resize handling ────────────────────────────────────
  bool get _canResizeDocked =>
      widget.onWidthPreview != null || widget.onWidthCommit != null;

  void _onResizeStart(DragStartDetails details) {
    _perf.start(PerfAction.sidebarResize, mode: _perfMode);
    setState(() => _draggingWidth = _drawerWidth);
  }

  void _onResizeUpdate(DragUpdateDetails details) {
    final base = _draggingWidth ?? _drawerWidth;
    final next = (base + details.delta.dx)
        .clamp(kSidebarWidthMin, _maxWidth)
        .toDouble();
    if (next == _draggingWidth) return;
    setState(() {
      _draggingWidth = next;
      _drawerWidth = next;
    });
    widget.onWidthPreview?.call(next);
  }

  void _onResizeEnd() {
    _perf.end();
    final committed = _draggingWidth;
    if (committed == null) return;
    setState(() => _draggingWidth = null);
    widget.onWidthCommit?.call(committed);
  }

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    _resolveWidth(screenWidth);
    final drawerBody = PaintCache(
      key: _drawerKey,
      perfLayer: PerfLayer.drawer,
      active: _sliding,
      child: _drawerNeeded ? widget.drawer : const SizedBox.expand(),
    );
    final surface = Theme.of(context).colorScheme.surface;
    final drawerBoundary = _isDocked || _isFloating
        ? Material(color: surface, child: drawerBody)
        : Drawer(
            width: _drawerWidth,
            backgroundColor: surface,
            shape: RoundedRectangleBorder(
              borderRadius: widget.displayMode == SidebarDisplayMode.overlay
                  ? const BorderRadius.horizontal(right: Radius.circular(16))
                  : BorderRadius.zero,
            ),
            child: drawerBody,
          );
    final content = PaintCache(
      key: _contentKey,
      perfLayer: PerfLayer.content,
      active: _sliding,
      pauseAnimations: _pauseContentAnimations,
      child: widget.child,
    );

    return AnimatedBuilder(
      animation: _isFloating ? _floatingFrame : _ac,
      builder: (context, _) {
        PerfMonitor.instance.mark(PerfMarker.sidebarBuild);
        final t = _ac.value;
        final w = _drawerWidth;
        final openNow = isSidebarOpen;
        final interceptBack = widget.handleBackExit || _drawerVisible;

        return SidebarScope(
          controller: this,
          displayMode: widget.displayMode,
          isDocked: _isDocked,
          isSidebarOpen: openNow,
          child: PopScope(
            canPop: !interceptBack,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop) _handleBackButton();
            },
            child: _isDocked
                ? _buildDockedLayout(context, w, t, drawerBoundary, content)
                : _buildDrawerLayout(w, t, drawerBoundary, content),
          ),
        );
      },
    );
  }

  Widget _buildDockedLayout(
    BuildContext context,
    double w,
    double t,
    Widget drawer,
    Widget content,
  ) {
    final theme = Theme.of(context);
    final visibleWidth = w * t;
    final showDivider = t > 0;
    final isDragging = _draggingWidth != null;
    final dividerColor = (isDragging || _hoveringDivider)
        ? theme.colorScheme.primary.withValues(alpha: 0.45)
        : theme.dividerColor;

    return Stack(
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ClipRect(
              child: SizedBox(
                width: visibleWidth,
                child: ExcludeFocus(
                  excluding: t <= 0,
                  child: ExcludeSemantics(
                    excluding: t <= 0,
                    child: OverflowBox(
                      minWidth: w,
                      maxWidth: w,
                      alignment: AlignmentDirectional.centerEnd,
                      child: MediaQuery.removePadding(
                        context: context,
                        removeRight: true,
                        child: drawer,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (showDivider)
              SizedBox(width: 1, child: ColoredBox(color: dividerColor)),
            Expanded(
              child: MediaQuery.removePadding(
                context: context,
                removeLeft: showDivider,
                child: content,
              ),
            ),
          ],
        ),
        if (_canResizeDocked && t >= 0.99)
          Positioned(
            top: 0,
            bottom: 0,
            left: math.max(0.0, visibleWidth - _resizeHandleWidth / 2),
            width: _resizeHandleWidth,
            child: MouseRegion(
              cursor: SystemMouseCursors.resizeColumn,
              onEnter: (_) => setState(() => _hoveringDivider = true),
              onExit: (_) => setState(() => _hoveringDivider = false),
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onHorizontalDragStart: _onResizeStart,
                onHorizontalDragUpdate: _onResizeUpdate,
                onHorizontalDragEnd: (_) => _onResizeEnd(),
                onHorizontalDragCancel: _onResizeEnd,
                child: const SizedBox.expand(),
              ),
            ),
          ),
      ],
    );
  }

  Widget _contentDrag(Widget child) {
    final enabled =
        !widget.hasScopedDragRegion || _ac.value > 0 || _draggingDrawer;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      dragStartBehavior: _isFloating
          ? DragStartBehavior.down
          : DragStartBehavior.start,
      onHorizontalDragStart: enabled ? _onDragStart : null,
      onHorizontalDragUpdate: enabled ? _onDragUpdate : null,
      onHorizontalDragEnd: enabled ? _onDragEnd : null,
      onHorizontalDragCancel: enabled ? _onDragCancel : null,
      child: child,
    );
  }

  Widget _buildDrawerLayout(double w, double t, Widget drawer, Widget content) {
    if (_isFloating) {
      return _contentDrag(
        FloatingSidebarLayout(
          width: w,
          progress: t,
          drawer: drawer,
          content: content,
          onDismiss: closeSidebar,
        ),
      );
    }
    final pushed = widget.displayMode == SidebarDisplayMode.push;

    return Stack(
      children: [
        Transform.translate(
          offset: Offset(pushed ? w * t : 0, 0),
          child: pushed ? _contentDrag(content) : content,
        ),
        Positioned.fill(
          child: IgnorePointer(
            ignoring: t <= 0,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: closeSidebar,
              onHorizontalDragStart: _onDragStart,
              onHorizontalDragUpdate: _onDragUpdate,
              onHorizontalDragEnd: _onDragEnd,
              onHorizontalDragCancel: _onDragCancel,
              child: ColoredBox(
                color: Colors.black.withValues(alpha: _maxScrimOpacity * t),
              ),
            ),
          ),
        ),
        if (!widget.hasScopedDragRegion)
          Positioned(
            top: 0,
            bottom: 0,
            left: 0,
            width: _edgeDragWidth,
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onHorizontalDragStart: _onDragStart,
              onHorizontalDragUpdate: _onDragUpdate,
              onHorizontalDragEnd: _onDragEnd,
              onHorizontalDragCancel: _onDragCancel,
              child: const SizedBox.expand(),
            ),
          ),
        Positioned(
          top: 0,
          bottom: 0,
          left: 0,
          width: w,
          child: Transform.translate(
            offset: Offset(-w * (1 - t), 0),
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onHorizontalDragStart: _onDragStart,
              onHorizontalDragUpdate: _onDragUpdate,
              onHorizontalDragEnd: _onDragEnd,
              onHorizontalDragCancel: _onDragCancel,
              child: drawer,
            ),
          ),
        ),
      ],
    );
  }
}
