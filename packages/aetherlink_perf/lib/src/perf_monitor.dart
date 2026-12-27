import 'dart:async';
import 'dart:ui' show FrameTiming;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import 'context_log.dart';
import 'frame_collector.dart';
import 'issue_detector.dart';
import 'memory_collector.dart';
import 'models/perf_context.dart';
import 'models/perf_models.dart';
import 'perf_report.dart';
import 'query_log.dart';
import 'stall_detector.dart';
import 'tree_scan.dart';

typedef PerfPage = ({bool streaming, int? messages});

/// The compact, always-current numbers the floating overlay paints.
class PerfLiveMetrics {
  const PerfLiveMetrics({
    this.fps = 0,
    this.idle = true,
    this.buildMs = 0,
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

  /// A fling or a settling drawer still counts as touching this long after the
  /// finger lifts.
  static const Duration _touchTail = Duration(milliseconds: 500);

  final FrameCollector _frames = FrameCollector();
  final MemoryCollector _memory = MemoryCollector();
  final QueryLog _queries = QueryLog();
  final PerfContextLog _contextLog = PerfContextLog();
  late final StallDetector _stalls = StallDetector(
    clock: _frames.nowUs,
    sceneAt: (us) => _contextLog.at(us).sceneAt(us).label,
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
  int _pointers = 0;
  int _runningQueries = 0;
  bool _running = false;
  double _refreshRate = 60;
  TreeScan? _tree;

  /// Called once per severe problem, the first time it shows up in a session.
  void Function(PerfIssue issue)? onSevereIssue;

  ValueListenable<PerfLiveMetrics> get live => _live;

  /// Detected problems, worst first; refreshed every few seconds.
  ValueListenable<List<PerfIssue>> get issues => _issues;

  bool get isRunning => _running;

  /// The context last reported by the host.
  PerfContext get context => _context;

  double get refreshRate => _refreshRate;
  double get budgetMs => _frames.budgetMs;
  Iterable<SceneStats> get scenes => _frames.scenes;

  void start() {
    if (_running) return;
    _running = true;
    WidgetsBinding.instance
      ..addTimingsCallback(_onTimings)
      ..addObserver(this);
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
    clear();
    _stalls.start();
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
    _touchTimer?.cancel();
    _stalls.stop();
    _pointers = 0;
    _context = PerfContext.empty;
    clear();
  }

  /// Throws away everything collected so far, e.g. to measure one scenario.
  void clear() {
    _refreshRate = _detectRefreshRate();
    _frames.reset(1000 / _refreshRate);
    _memory.reset();
    _queries.clear();
    _stalls.clear();
    _contextLog
      ..clear()
      ..record(_frames.epochUs, _context);
    _tree = null;
    _reported.clear();
    _live.value = const PerfLiveMetrics();
    _issues.value = const [];
  }

  // --- Host-reported context -------------------------------------------------

  /// The current router location, e.g. `/chat`.
  void setRoute(String? route) {
    if (route == _context.route) return;
    final page = _pages[route] ?? _blankPage;
    _update(
      (c) => PerfContext(
        route: route,
        touching: c.touching,
        streaming: page.streaming,
        messages: page.messages,
        transitionUs: _frames.nowUs(),
      ),
    );
  }

  /// A page, sheet or dialog is opening or closing.
  void markTransition() =>
      _update((c) => c.copyWith(transitionUs: _frames.nowUs()));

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
    final target = route ?? _context.route;
    final page = _pages[target] = change(_pages[target] ?? _blankPage);
    if (target != _context.route) return;
    _update(
      (c) => PerfContext(
        route: c.route,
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
    _context = f(_context);
    if (_running) _contextLog.record(_frames.nowUs(), _context);
  }

  void _onPointer(PointerEvent event) {
    if (event is PointerDownEvent) {
      _pointers++;
      _touchTimer?.cancel();
      _update((c) => c.copyWith(touching: true));
    } else if (event is PointerUpEvent || event is PointerCancelEvent) {
      if (_pointers > 0) _pointers--;
      if (_pointers > 0) return;
      _touchTimer?.cancel();
      _touchTimer = Timer(
        _touchTail,
        () => _update((c) => c.copyWith(touching: false)),
      );
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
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
    if (!_running) return run();
    final startUs = _frames.nowUs();
    final ahead = _runningQueries++;
    return run().whenComplete(() => _runningQueries--).then((result) {
      if (_running && startUs >= _frames.epochUs) {
        _queries.add(
          sql: sql,
          startUs: startUs,
          endUs: _frames.nowUs(),
          rows: rows?.call(result) ?? 0,
          scene: _contextLog.at(startUs).sceneAt(startUs).label,
          ahead: ahead,
        );
      }
      return result;
    });
  }

  void _onTimings(List<FrameTiming> timings) =>
      _frames.addTimings(timings, _contextLog.at);

  void _onTick() {
    _memory.sample(_frames.elapsedMs);
    // Panels that idle at a lower rate only report their real one once the app
    // starts moving.
    final rate = _detectRefreshRate();
    if (rate > _refreshRate) {
      _refreshRate = rate;
      _frames.budgetMs = 1000 / rate;
    }
    final live = _frames.liveFps();
    final cost = _frames.liveCost;
    _live.value = PerfLiveMetrics(
      fps: live.fps,
      idle: live.idle,
      buildMs: cost.buildMs,
      rasterMs: cost.rasterMs,
      slowPct: _frames.slowPct,
      rssMb: _memory.rssMb,
      imageCacheMb: _memory.imageMb,
    );
    if (++_tick % _ticksPerDetection == 0) _detect();
  }

  void _detect() {
    final found = const IssueDetector().detect(
      frames: _frames,
      stalls: _stalls.stalls,
      queries: _queries,
      memory: _memory,
      tree: _tree,
    );
    _issues.value = found;
    for (final issue in found) {
      if (issue.isSevere && _reported.add(issue.key)) {
        onSevereIssue?.call(issue);
      }
    }
  }

  // --- Report ----------------------------------------------------------------

  /// Builds the report. [scanTree] walks everything on screen, which can take a
  /// few frames; skip it when nobody asked for the report.
  PerfReport report({
    Map<String, Object?> device = const {},
    bool scanTree = true,
  }) {
    if (scanTree) _tree = TreeScan.capture();
    _detect();
    return PerfReport(
      createdAt: DateTime.now(),
      device: device,
      refreshRate: _refreshRate,
      issues: _issues.value,
      frames: _frames,
      stalls: _stalls.stalls,
      queries: _queries,
      memory: _memory,
      tree: _tree,
    );
  }

  double _detectRefreshRate() {
    try {
      final dispatcher = WidgetsBinding.instance.platformDispatcher;
      final view = dispatcher.implicitView ?? dispatcher.views.first;
      final rate = view.display.refreshRate;
      if (rate >= 30 && rate <= 240) return rate;
    } catch (_) {}
    return 60;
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
