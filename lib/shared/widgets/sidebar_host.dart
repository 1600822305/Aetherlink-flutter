/// Responsive sidebar host shared by main shells (chat & agent).
///
/// * Narrow viewports (`width < kSidebarMobileBreakpoint`): renders a mobile
///   drawer that slides in from the left edge in either `overlay` (over a
///   scrim) or `push` (translating the main page right) style, with left-edge
///   open-drag, scrim tap/drag close, IME dismiss, and back-button handling.
/// * Wide viewports (`width >= kSidebarMobileBreakpoint`, tablets & desktops):
///   renders a docked side-by-side split layout with the sidebar visible by
///   default, collapsible via [SidebarController.toggleSidebar], and resizable
///   by dragging the divider between the sidebar and the main content.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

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

/// Exposes the host's [SidebarController] and current layout snapshot
/// ([isDocked], [isSidebarOpen]) to descendants (top bar + sidebar).
class SidebarScope extends InheritedWidget {
  const SidebarScope({
    required this.controller,
    required this.isDocked,
    required this.isSidebarOpen,
    required super.child,
    super.key,
  });

  final SidebarController controller;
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

  /// Subscribes the caller to layout mode ([isDocked]) and open/collapsed
  /// ([isSidebarOpen]) changes.
  static SidebarScope? watch(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SidebarScope>();

  @override
  bool updateShouldNotify(SidebarScope oldWidget) =>
      controller != oldWidget.controller ||
      isDocked != oldWidget.isDocked ||
      isSidebarOpen != oldWidget.isSidebarOpen;
}

/// Responsive host for [child] (main page) and [drawer] (sidebar).
class SidebarHost extends StatefulWidget {
  const SidebarHost({
    required this.child,
    required this.drawer,
    this.width = 350,
    this.pushContent = false,
    this.dockedCollapsed = false,
    this.onDockedCollapsedChanged,
    this.onWidthPreview,
    this.onWidthCommit,
    this.onOpened,
    this.handleBackExit = false,
    super.key,
  });

  /// Main content page (e.g. chat or agent [Scaffold]).
  final Widget child;

  /// Sidebar widget (e.g. `ChatSidebar` or `AgentSidebar`).
  final Widget drawer;

  /// Desired sidebar width (px), clamped to `[kSidebarWidthMin, safeMax]`.
  final double width;

  /// In narrow-screen drawer mode, translates [child] right by drawer width
  /// instead of sliding over it with a scrim.
  final bool pushContent;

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

  @override
  State<SidebarHost> createState() => _SidebarHostState();
}

class _SidebarHostState extends State<SidebarHost>
    with SingleTickerProviderStateMixin
    implements SidebarController {
  static const double _edgeDragWidth = 24;
  static const double _minFlingVelocity = 365;
  static const double _flingVelocity = 1.5;
  static const double _maxScrimOpacity = 0.54;
  static const double _resizeHandleWidth = 8;
  static const Duration _dockedAnimDuration = Duration(milliseconds: 220);

  late final AnimationController _ac;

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

  @override
  void initState() {
    super.initState();
    _ac = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 250),
    );
    _ac.addListener(_onProgress);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final screenWidth = MediaQuery.sizeOf(context).width;
    final docked = isWideSidebarLayout(screenWidth);
    _maxWidth = safeMaxSidebarWidth(screenWidth);
    _drawerWidth = (_draggingWidth ?? widget.width)
        .clamp(kSidebarWidthMin, _maxWidth)
        .toDouble();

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
      _draggingWidth = null;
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
    if (_draggingWidth == null) {
      _drawerWidth = widget.width.clamp(kSidebarWidthMin, _maxWidth).toDouble();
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
    final v = _ac.value;
    if (!_isDocked) {
      if (_lastValue <= 0.01 && v > 0.01) _dismissKeyboard();
      final open = v > 0.5;
      if (open && !_wasOpen) widget.onOpened?.call();
      _wasOpen = open;
    } else {
      _wasOpen = v > 0.5;
    }
    _lastValue = v;
  }

  void _dismissKeyboard() {
    FocusManager.instance.primaryFocus?.unfocus();
    try {
      SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
    } catch (_) {}
  }

  @override
  void dispose() {
    _ac.removeListener(_onProgress);
    _ac.dispose();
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

  @override
  void openSidebar() {
    if (_isDocked) {
      _setDockedOpen(true);
    } else {
      _ac.fling(velocity: _flingVelocity);
    }
  }

  @override
  void closeSidebar() {
    if (_isDocked) {
      _setDockedOpen(false);
    } else {
      _ac.fling(velocity: -_flingVelocity);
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

  @override
  void closeIfDrawer() {
    if (!_isDocked && isSidebarOpen) {
      closeSidebar();
    }
  }

  @override
  bool get isSidebarOpen => _isDocked ? _targetDockedOpen : _ac.value > 0.5;

  @override
  bool get isDocked => _isDocked;

  // ── Back-button handling ───────────────────────────────────────────────────
  void _handleBackButton() {
    if (!_isDocked && isSidebarOpen) {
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
    if (_drawerWidth <= 0) return;
    _ac.value = (_ac.value + details.primaryDelta! / _drawerWidth).clamp(
      0.0,
      1.0,
    );
  }

  void _onDragStart(DragStartDetails details) => _ac.stop();

  void _onDragEnd(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0.0;
    final bool open;
    if (velocity.abs() >= _minFlingVelocity) {
      open = velocity > 0;
    } else {
      open = _ac.value >= 0.5;
    }
    _ac.fling(velocity: open ? _flingVelocity : -_flingVelocity);
  }

  // ── Wide docked divider resize handling ────────────────────────────────────
  bool get _canResizeDocked =>
      widget.onWidthPreview != null || widget.onWidthCommit != null;

  void _onResizeStart(DragStartDetails details) {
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
    final committed = _draggingWidth;
    if (committed == null) return;
    setState(() => _draggingWidth = null);
    widget.onWidthCommit?.call(committed);
  }

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    _maxWidth = safeMaxSidebarWidth(screenWidth);
    _drawerWidth = (_draggingWidth ?? widget.width)
        .clamp(kSidebarWidthMin, _maxWidth)
        .toDouble();

    final drawerBoundary = RepaintBoundary(child: widget.drawer);
    final narrowChildBoundary = _isDocked
        ? null
        : RepaintBoundary(child: widget.child);

    return AnimatedBuilder(
      animation: _ac,
      builder: (context, _) {
        final t = _ac.value;
        final w = _drawerWidth;
        final openNow = isSidebarOpen;
        final interceptBack = widget.handleBackExit || (!_isDocked && openNow);

        return SidebarScope(
          controller: this,
          isDocked: _isDocked,
          isSidebarOpen: openNow,
          child: PopScope(
            canPop: !interceptBack,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop) _handleBackButton();
            },
            child: _isDocked
                ? _buildDockedLayout(context, w, t, drawerBoundary)
                : _buildDrawerLayout(
                    w,
                    t,
                    drawerBoundary,
                    narrowChildBoundary!,
                  ),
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
                child: widget.child,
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

  Widget _buildDrawerLayout(double w, double t, Widget drawer, Widget content) {
    final pushed = widget.pushContent;

    return Stack(
      children: [
        Transform.translate(
          offset: Offset(pushed ? w * t : 0, 0),
          child: pushed
              ? GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onHorizontalDragStart: _onDragStart,
                  onHorizontalDragUpdate: _onDragUpdate,
                  onHorizontalDragEnd: _onDragEnd,
                  child: content,
                )
              : content,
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
              child: ColoredBox(
                color: Colors.black.withValues(alpha: _maxScrimOpacity * t),
              ),
            ),
          ),
        ),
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
              child: drawer,
            ),
          ),
        ),
      ],
    );
  }
}
