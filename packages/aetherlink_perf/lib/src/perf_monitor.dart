import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'baseline.dart';
import 'context_log.dart';
import 'diagnostics.dart';
import 'frame_collector.dart';
import 'issue_detector.dart';
import 'memory_collector.dart';
import 'models/perf_context.dart';
import 'models/perf_models.dart';
import 'perf_report.dart';
import 'query_log.dart';
import 'stall_detector.dart';
import 'tree_scan.dart';

/// 每个交互源持有一个，不保存 State 或 BuildContext。
class PerfActionTracker {
  bool get isActive => PerfMonitor.instance._actions.containsKey(this);

  void start(PerfAction action, {PerfSidebarMode? mode}) {
    final monitor = PerfMonitor.instance;
    if (monitor.isCollecting) {
      monitor._setAction(this, (action: action, mode: mode));
    }
  }

  void end({bool cancelled = false}) {
    final monitor = PerfMonitor.instance;
    if (monitor.isCollecting) {
      monitor._setAction(this, null, cancelled: cancelled);
    }
  }
}

typedef PerfPage = ({bool streaming, int? messages});

/// The compact, always-current numbers the floating overlay paints.
class PerfLiveMetrics {
  const PerfLiveMetrics({
    this.fps = 0,
    this.idle = true,
    this.buildMs = 0,
    this.rasterWaitMs = 0,
    this.scene,
    this.rasterMs = 0,
    this.slowPct = 0,
    this.rssMb = 0,
    this.imageCacheMb = 0,
  });

  /// Frame rate during the most recent motion; 0 before there was any.
  final double fps;

  /// Nothing is animating right now, so [fps] is the last reading, not a live
  /// one.
  final bool idle;
  final double buildMs;
  final double rasterWaitMs;
  final String? scene;
  final double rasterMs;
  final double slowPct;
  final double rssMb;
  final double imageCacheMb;
}

/// Owns the collectors, holds the context the host reports, and keeps the list
/// of detected problems up to date while running.
///
/// Costs next to nothing when stopped. [start] and [stop] are idempotent, so
/// the host can wire them to a settings toggle freely.
class PerfMonitor with WidgetsBindingObserver {
  PerfMonitor._();

  static final PerfMonitor instance = PerfMonitor._();

  /// Fast enough for a live gauge, slow enough not to show up in its own data.
  static const Duration _tickInterval = Duration(milliseconds: 500);
  static const int _ticksPerDetection = 6;

  /// 仅用于没有识别出具体操作的触摸。
  static const Duration _touchTail = Duration(milliseconds: 500);

  final FrameCollector _frames = FrameCollector();
  final _traces = PerfTraceLog();
  final _actions = <PerfActionTracker, PerfActivity>{};
  final _changes = ListQueue<Map<String, Object?>>();
  final _nextFrame = <PerfMarker, int>{};
  PerfTrace? _drawing;
  PerfActivity? _finishingAction;
  int? _actionEndedUs;
  int _queryGeneration = 0;
  int _segment = 0;
  int _lastReported = 0;
  int _session = 0;
  int _discardedChanges = 0;
  int get session => _session;
  PerfBaseline? baseline;
  bool _hadOperation = false;
  bool _foreground = true;
  String? _lastRoute;
  Map<PerfWork, Map<String, int>> get overhead => _traces.overhead;
  bool get hasMixedBudgets => _frames.hasMixedBudgets;
  PerfComparison? get comparison =>
      baseline?.compare(_refreshRate, scenes, hasMixedBudgets: hasMixedBudgets);
  String get currentScene => _context.sceneAt(_frames.nowUs()).label;
  final MemoryCollector _memory = MemoryCollector();
  final QueryLog _queries = QueryLog();
  final PerfContextLog _contextLog = PerfContextLog();
  late final StallDetector _stalls = StallDetector(
    clock: _frames.nowUs,
    sceneAt: (us) => _contextLog.atOrUnknown(us).sceneAt(us).label,
  );

  final ValueNotifier<PerfLiveMetrics> _live = ValueNotifier(
    const PerfLiveMetrics(),
  );
  final ValueNotifier<List<PerfIssue>> _issues = ValueNotifier(const []);
  final Set<String> _reported = {};

  /// What each page last said about itself. Pages stay mounted underneath the
  /// current one and only report changes, so returning to one has to bring its
  /// values back, and a covered one must not speak for the page on top.
  final Map<String?, PerfPage> _pages = {};
  static const PerfPage _blankPage = (streaming: false, messages: null);

  PerfContext _context = PerfContext.empty;
  Timer? _timer;
  Timer? _touchTimer;
  int _tick = 0;
  final _pointers = <int>{};
  int _runningQueries = 0;
  bool _running = false;
  double _refreshRate = 60;

  /// 每个严重问题首次出现时通知，最多记忆最近 1024 个问题。
  void Function(PerfIssue issue)? onSevereIssue;

  ValueListenable<PerfLiveMetrics> get live => _live;

  /// Detected problems, worst first; refreshed every few seconds.
  ValueListenable<List<PerfIssue>> get issues => _issues;

  bool get isRunning => _running;
  bool get isCollecting => _running && _foreground;

  /// The context last reported by the host.
  PerfContext get context => _context;

  double get refreshRate => _refreshRate;
  double get budgetMs => _frames.budgetMs;
  Iterable<SceneStats> get scenes => _frames.scenes;

  void start() {
    if (_running) return;
    _running = true;
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
    if (_context.route == null && _lastRoute != null) setRoute(_lastRoute);
    WidgetsBinding.instance
      ..addTimingsCallback(_onTimings)
      ..addObserver(this);
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
    clear();
    if (_foreground) _stalls.start();
    _scheduleFrameRecord();
    _timer = Timer.periodic(_tickInterval, (_) => _onTick());
  }

  void stop() {
    if (!_running) return;
    _running = false;
    WidgetsBinding.instance
      ..removeTimingsCallback(_onTimings)
      ..removeObserver(this);
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    _timer?.cancel();
    _stalls.stop();
    _context = PerfContext.empty;
    clear();
  }

  void _cancelInput() {
    _segment++;
    _touchTimer?.cancel();
    _pointers.clear();
    _actions.clear();
    _hadOperation = false;
    _finishingAction = null;
    _nextFrame.clear();
  }

  /// Throws away everything collected so far, e.g. to measure one scenario.
  void clear() {
    _session++;
    _tick = 0;
    _queryGeneration++;
    _runningQueries = 0;
    _lastReported = 0;
    _cancelInput();
    _drawing = null;
    _drawingContext = null;
    _context = PerfContext(
      route: _context.route,
      streaming: _context.streaming,
      messages: _context.messages,
      isForeground: _foreground,
    );
    _traces.clear();
    _changes.clear();
    _discardedChanges = 0;
    _refreshRate = _detectRefreshRate();
    _frames.reset(1000 / _refreshRate);
    if (_running) _recordChange(_frames.epochUs);
    _memory.reset();
    _queries.clear();
    _stalls.clear();
    _contextLog
      ..clear()
      ..record(_frames.epochUs, _context);
    _reported.clear();
    _live.value = const PerfLiveMetrics();
    _issues.value = const [];
  }

  // --- Host-reported context -------------------------------------------------

  /// Only pass a route template, never a resolved URI or a query string.
  void setRoute(String? route) {
    _lastRoute = route;
    if (route == _context.route) return;
    _enterPage(route);
  }

  void _enterPage(String? route) {
    _cancelInput();
    final page = _pages[route] ?? _blankPage;
    _update(
      (_) => PerfContext(
        route: route,
        streaming: page.streaming,
        messages: page.messages,
        isForeground: _foreground,
        transitionUs: isCollecting ? _frames.nowUs() : null,
      ),
    );
  }

  /// A page, sheet or dialog is opening or closing.
  void markTransition() {
    if (isCollecting) _enterPage(_context.route);
  }

  /// Whether the main list is being dragged or flung.
  void setScrolling(bool value) => _update((c) => c.copyWith(scrolling: value));

  /// Whether a model response is currently streaming on the page at [route]
  /// (the current one by default).
  void setStreaming(bool value, {String? route}) => _report(
    route,
    (page) => (streaming: value, messages: page.messages),
  );

  /// Number of messages in the conversation shown by the page at [route].
  void setMessages(int count, {String? route}) =>
      _report(route, (page) => (streaming: page.streaming, messages: count));

  /// Forgets what the page at [route] reported, e.g. when it goes away.
  void resetPageContext({String? route}) => _report(route, (_) => _blankPage);

  void _report(String? route, PerfPage Function(PerfPage page) change) {
    final target = route ?? _context.route ?? _lastRoute;
    final previous = _pages[target] ?? _blankPage;
    final page = change(previous);
    if (previous == page) return;
    if (_pages.length >= 60 &&
        !_pages.containsKey(target) &&
        page != _blankPage) {
      _pages.remove(_pages.keys.first);
    }
    if (page == _blankPage) {
      _pages.remove(target);
    } else {
      _pages[target] = page;
    }
    if (target != _context.route) return;
    _update(
      (c) => PerfContext(
        route: c.route,
        operation: c.operation,
        isForeground: c.isForeground,
        touching: c.touching,
        scrolling: c.scrolling,
        streaming: page.streaming,
        messages: page.messages,
        transitionUs: c.transitionUs,
      ),
    );
  }

  // The host keeps reporting while stopped (the toggle hydrates after the first
  // route report); only the history is gated on running.
  void _update(PerfContext Function(PerfContext) f) {
    final previous = _context;
    _context = f(previous);
    if (!_running || previous == _context) return;
    final now = _frames.nowUs();
    _contextLog.record(now, _context);
    if (_inFrame && _foreground) _drawingContext = _context;
    if (previous.operation != _context.operation ||
        previous.isForeground != _context.isForeground ||
        previous.route != _context.route) {
      _recordChange(now);
    }
  }

  void _recordChange(int now) {
    if (_changes.length >= 512) {
      _changes.removeFirst();
      _discardedChanges++;
    }
    _changes.add({
      'atUs': now - _frames.epochUs,
      'route': _context.route,
      'action': _context.operation?.action.name,
      'foreground': _context.isForeground,
      if (_context.operation?.mode case final mode?) 'sidebarMode': mode.name,
    });
  }

  void _setAction(
    PerfActionTracker source,
    PerfActivity? activity, {
    bool cancelled = false,
  }) {
    if (_actions[source] == activity) return;
    _actions.remove(source);
    if (activity != null) {
      _actions[source] = activity;
      _hadOperation = true;
      _touchTimer?.cancel();
    }
    final current = _actions.values.lastOrNull;
    _finishingAction = !cancelled && current == null
        ? _context.operation
        : null;
    _actionEndedUs = _inFrame ? null : _frames.nowUs();
    _update(
      (c) => c.copyWith(
        operation: current,
        clearOperation: current == null,
        touching: _pointers.isNotEmpty,
        scrolling:
            current?.action == PerfAction.messageScroll ||
            current?.action == PerfAction.eventScroll,
      ),
    );
  }

  bool get _inFrame {
    final phase = SchedulerBinding.instance.schedulerPhase;
    return phase != SchedulerPhase.idle &&
        phase != SchedulerPhase.postFrameCallbacks;
  }

  PerfContext? _drawingContext;
  bool _frameCallbackPending = false;

  void _scheduleFrameRecord() {
    if (_frameCallbackPending) return;
    _frameCallbackPending = true;
    SchedulerBinding.instance.addPostFrameCallback(_finishFrame);
  }

  // 本机 SDK 在执行完 transientCallbacks 后才更新 frameData。动画、布局、
  // 制图先共用本帧缓冲，帧末才绑定引擎帧号。此回调本身不请求下一帧。
  void _finishFrame(Duration _) {
    _frameCallbackPending = false;
    if (!_running) return;
    _scheduleFrameRecord();
    if (!_foreground) return;
    final start = _frames.nowUs();
    final trace = _drawing ?? PerfTrace();
    final rate = _detectRefreshRate();
    if ((rate - _refreshRate).abs() > 0.5) {
      _refreshRate = rate;
      _frames.budgetMs = 1000 / rate;
    }
    final context = _drawingContext ?? _context;
    if (context.operation == null && _finishingAction != null) {
      trace.finishingAction = _finishingAction;
      trace.actionEndedUs = _actionEndedUs;
    }
    _nextFrame.forEach(trace.add);
    trace
      ..context = context
      ..segment = _segment
      ..budgetMs = budgetMs;
    _traces.record(
      WidgetsBinding.instance.platformDispatcher.frameData.frameNumber,
      trace,
    );
    _drawing = null;
    _drawingContext = null;
    _finishingAction = null;
    _nextFrame.clear();
    _traces.recordWork(PerfWork.frame, _frames.nowUs() - start);
  }

  void mark(PerfMarker marker) {
    if (!isCollecting) return;
    final start = _frames.nowUs();
    if (_inFrame) {
      (_drawing ??= PerfTrace()).add(marker);
      _drawingContext ??= _context;
    } else {
      _nextFrame[marker] = (_nextFrame[marker] ?? 0) + 1;
    }
    _traces.recordWork(PerfWork.probe, _frames.nowUs() - start);
  }

  /// 这里只量同步提交离屏制图的时间，GPU 工作可能在以后才结束。
  T capture<T>(PerfMarker marker, int pixels, T Function() run) {
    if (!_running || !_foreground || !_inFrame) return run();
    final start = _frames.nowUs();
    final result = run();
    final sync = _frames.nowUs() - start;
    final trace = (_drawing ??= PerfTrace())..add(marker);
    _drawingContext ??= _context;
    if (trace.captures.length < 8) {
      trace.captures.add((
        marker: marker,
        atUs: start - _frames.epochUs,
        syncUs: sync,
        pixels: pixels,
      ));
    } else {
      trace.omittedCaptures++;
    }
    return result;
  }

  T measure<T>(PerfWork work, T Function() run) {
    if (!_running) return run();
    final start = _frames.nowUs();
    try {
      return run();
    } finally {
      _traces.recordWork(work, _frames.nowUs() - start);
    }
  }

  void _onPointer(PointerEvent event) {
    if (!isCollecting) return;
    if (event is PointerDownEvent) {
      if (_pointers.isEmpty) {
        _hadOperation = _actions.isNotEmpty;
        _finishingAction = null;
      }
      _pointers.add(event.pointer);
      _touchTimer?.cancel();
      _update((c) => c.copyWith(touching: true));
    } else if (event is PointerUpEvent || event is PointerCancelEvent) {
      if (!_pointers.remove(event.pointer) || _pointers.isNotEmpty) return;
      if (event is PointerCancelEvent) _finishingAction = null;
      if (_hadOperation || event is PointerCancelEvent) {
        _update((c) => c.copyWith(touching: false));
        return;
      }
      _touchTimer?.cancel();
      _touchTimer = Timer(
        _touchTail,
        () => _update((c) => c.copyWith(touching: false)),
      );
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final resumed = state == AppLifecycleState.resumed;
    if (!_running || _foreground == resumed) return;
    _foreground = resumed;
    _queryGeneration++;
    _runningQueries = 0;
    _cancelInput();
    _drawing = null;
    _drawingContext = null;
    _update(
      (c) => PerfContext(
        route: c.route,
        messages: c.messages,
        streaming: c.streaming,
        isForeground: resumed,
      ),
    );
    if (resumed) {
      _stalls.start();
    } else {
      _stalls.stop();
    }
  }

  // --- Collection ------------------------------------------------------------

  /// Times a database call. Returns [run]'s own future when stopped.
  Future<T> traceQuery<T>(
    String sql,
    Future<T> Function() run, {
    int Function(T result)? rows,
  }) {
    if (!isCollecting) return run();
    final generation = _queryGeneration;
    final startUs = _frames.nowUs();
    final scene = _context.sceneAt(startUs);
    final ahead = _runningQueries++;
    Future<T> pending;
    try {
      pending = run();
    } catch (_) {
      if (generation == _queryGeneration) _runningQueries--;
      rethrow;
    }
    return pending
        .whenComplete(() {
          if (generation == _queryGeneration) _runningQueries--;
        })
        .then((result) {
          if (isCollecting && generation == _queryGeneration) {
            final endUs = _frames.nowUs();
            _queries.add(
              sql: sql,
              startUs: startUs,
              endUs: endUs,
              rows: rows?.call(result) ?? 0,
              scene: scene.label,
              ahead: ahead,
            );
            _traces.recordWork(PerfWork.query, _frames.nowUs() - endUs);
          }
          return result;
        });
  }

  void _onTimings(List<FrameTiming> timings) {
    if (!_running || timings.isEmpty) return;
    measure(PerfWork.timings, () {
      _frames.addTimings(timings, _contextLog.atOrUnknown, traces: _traces);
      _lastReported = timings.last.frameNumber;
      _traces.discardThrough(_lastReported);
    });
  }

  /// 只等点击前已绘制的帧。引擎可能跳过某帧，因此等待必须有上限。
  Future<void> waitForTimings() async {
    final target = _traces.latest;
    if (!isCollecting || target == null || target <= _lastReported) return;
    final session = _session;
    final done = Completer<void>();
    void receive(List<FrameTiming> batch) {
      if (!done.isCompleted &&
          (_session != session || batch.any((t) => t.frameNumber >= target))) {
        done.complete();
      }
    }

    final binding = WidgetsBinding.instance;
    binding.addTimingsCallback(receive);
    try {
      await done.future.timeout(
        const Duration(milliseconds: 1250),
        onTimeout: () {},
      );
    } finally {
      binding.removeTimingsCallback(receive);
    }
  }

  void _onTick() {
    if (!isCollecting) return;
    measure(PerfWork.tick, _refreshLive);
    if (++_tick % _ticksPerDetection == 0) _detect();
  }

  void _refreshLive() {
    _memory.sample(_frames.elapsedMs);
    final live = _frames.liveFps();
    final cost = _frames.liveCost;
    _live.value = PerfLiveMetrics(
      fps: live.fps,
      idle: live.idle,
      buildMs: cost.buildMs,
      rasterWaitMs: cost.waitMs,
      scene: _frames.frames.lastOrNull?.scene.label,
      rasterMs: cost.rasterMs,
      slowPct: _frames.slowPct,
      rssMb: _memory.rssMb,
      imageCacheMb: _memory.imageMb,
    );
  }

  List<PerfIssue> _detect({TreeScan? tree, bool notify = true}) =>
      measure(PerfWork.detection, () {
        final found = const IssueDetector().detect(
          frames: _frames,
          stalls: _stalls.stalls,
          queries: _queries,
          memory: _memory,
          tree: tree,
        );
        _issues.value = found;
        if (notify) {
          for (final issue in found) {
            if (issue.isSevere && _reported.add(issue.key)) {
              if (_reported.length > 1024) _reported.remove(_reported.first);
              onSevereIssue?.call(issue);
            }
          }
        }
        return found;
      });

  // --- Report ----------------------------------------------------------------

  /// Builds the report. [scanTree] walks everything on screen, which can take a
  /// few frames; skip it when nobody asked for the report.
  PerfReport report({
    Map<String, Object?> device = const {},
    bool scanTree = true,
  }) {
    final tree = scanTree ? measure(PerfWork.tree, TreeScan.capture) : null;
    final found = _detect(tree: tree, notify: false);
    final work = overhead;
    final snapshot = measure(
      PerfWork.snapshot,
      () => PerfReport(
        createdAt: DateTime.now(),
        overhead: work,
        operations: _changes.toList(),
        discardedChanges: _discardedChanges,
        evictedTraces: _traces.evicted,
        pendingTraces: _traces.pending,
        comparison: comparison,
        device: Map.of(device),
        refreshRate: _refreshRate,
        issues: found,
        frames: _frames,
        stalls: _stalls.stalls,
        queries: _queries,
        memory: _memory,
        tree: tree,
      ),
    );
    if (_running) work[PerfWork.snapshot] = _traces.cost(PerfWork.snapshot);
    return snapshot;
  }

  double _detectRefreshRate() {
    try {
      final dispatcher = WidgetsBinding.instance.platformDispatcher;
      final view = dispatcher.implicitView ?? dispatcher.views.first;
      final rate = view.display.refreshRate;
      if (rate >= 30 && rate <= 240) return rate;
    } catch (_) {}
    return _refreshRate;
  }
}

/// Tells [PerfMonitor] about page and dialog changes, so the frames spent
/// opening one are told apart from ordinary use.
class PerfRouteObserver extends NavigatorObserver {
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      PerfMonitor.instance.markTransition();

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      PerfMonitor.instance.markTransition();

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) =>
      PerfMonitor.instance.markTransition();
}
