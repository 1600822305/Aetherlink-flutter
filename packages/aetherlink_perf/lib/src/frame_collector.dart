import 'dart:collection' show ListQueue;
import 'dart:developer' show Timeline;
import 'dart:math' as math;
import 'dart:ui' show FramePhase, FrameTiming;

import 'diagnostics.dart';
import 'histogram.dart';
import 'models/perf_context.dart';
import 'models/perf_models.dart';

/// One captured frame.
class FrameSample {
  const FrameSample({
    required this.atMs,
    required this.atUs,
    required this.delayMs,
    required this.buildMs,
    required this.rasterMs,
    required this.totalMs,
    required this.scene,
    this.messages,
    required this.frameNumber,
    required this.rasterWaitMs,
    required this.budgetMs,
    this.trace,
    this.previousWaitMs,
    this.previousCaptures = const [],
  });

  /// Milliseconds from the session start to the frame's vsync.
  final int atMs;
  final int atUs;

  /// Vsync to build start: time the UI thread spent finishing something else.
  final double delayMs;
  final double buildMs;
  final double rasterMs;
  final double totalMs;
  final PerfScene scene;
  final int? messages;
  final int frameNumber;
  final double rasterWaitMs;
  final double budgetMs;
  final PerfTrace? trace;
  final double? previousWaitMs;
  final List<PerfMarker> previousCaptures;
  bool get isSlow => costMs > budgetMs;
  int get estimatedMissed => isSlow ? (costMs / budgetMs).ceil() - 1 : 0;
  bool get hasLongWait => rasterWaitMs > budgetMs;

  /// Waking the UI thread takes a little while even when it is free.
  double get _blockedMs => delayMs > 4 ? delayMs : 0;

  /// UI and raster threads are pipelined, so a frame is only late when one of
  /// them overruns; [totalMs] can near two periods without any visible jank.
  double get costMs => math.max(_blockedMs + buildMs, rasterMs);

  FrameBound get bound => rasterMs >= _blockedMs + buildMs
      ? FrameBound.raster
      : _blockedMs > buildMs
      ? FrameBound.blocked
      : FrameBound.build;
}

/// Everything measured for one [PerfScene].
class SceneStats {
  SceneStats(this.scene);

  final PerfScene scene;
  final Histogram _build = Histogram();
  final Histogram _raster = Histogram();
  final Histogram _wait = Histogram();
  final Histogram _total = Histogram();
  final markers = <PerfMarker, MarkerStats>{};
  int waitFrames = 0;
  int waitOnlyFrames = 0;
  int slowAfterWait = 0;
  int longestSlowRun = 0;
  int isolatedSlowFrames = 0;
  int slowRuns = 0;
  int estimatedMissed = 0;
  int buildOverruns = 0;
  int uiOverruns = 0;
  int bothOverruns = 0;
  int previousWaitSamples = 0;
  double maxWaitPeriods = 0;
  int rasterOverruns = 0;
  int frames = 0;
  int slowFrames = 0;
  int frozenFrames = 0;
  int motionFrames = 0;
  int motionUs = 0;

  Stat get build => _build.toStat();
  Stat get raster => _raster.toStat();
  Stat get rasterWait => _wait.toStat();
  Stat get total => _total.toStat();
  double get slowPct => frames == 0 ? 0 : slowFrames / frames;

  /// Frame rate while frames were coming continuously, 0 if they never were.
  double get fps => motionUs < 100000 ? 0 : motionFrames * 1e6 / motionUs;

  Map<String, dynamic> toJson() => SceneSummary(this).toJson();
}

/// 快照只保留统计值，既不共享后续帧的计数，也不传输整张直方图。
class SceneSummary {
  SceneSummary(SceneStats source)
    : scene = source.scene,
      build = source.build,
      raster = source.raster,
      rasterWait = source.rasterWait,
      total = source.total,
      fps = source.fps,
      slowPct = source.slowPct,
      frames = source.frames,
      motionUs = source.motionUs,
      motionFrames = source.motionFrames,
      slowFrames = source.slowFrames,
      buildOverruns = source.buildOverruns,
      uiOverruns = source.uiOverruns,
      bothOverruns = source.bothOverruns,
      rasterOverruns = source.rasterOverruns,
      previousWaitSamples = source.previousWaitSamples,
      waitFrames = source.waitFrames,
      waitOnlyFrames = source.waitOnlyFrames,
      slowAfterWait = source.slowAfterWait,
      isolatedSlowFrames = source.isolatedSlowFrames,
      slowRuns = source.slowRuns,
      longestSlowRun = source.longestSlowRun,
      estimatedMissed = source.estimatedMissed,
      frozenFrames = source.frozenFrames,
      markers = {
        for (final e in source.markers.entries) e.key: e.value.snapshot(),
      };

  final PerfScene scene;
  final Stat build, raster, rasterWait, total;
  final double fps, slowPct;
  final int frames,
      motionUs,
      motionFrames,
      slowFrames,
      buildOverruns,
      uiOverruns,
      bothOverruns,
      rasterOverruns,
      previousWaitSamples,
      waitFrames,
      waitOnlyFrames,
      slowAfterWait,
      isolatedSlowFrames,
      slowRuns,
      longestSlowRun,
      estimatedMissed,
      frozenFrames;
  final Map<PerfMarker, MarkerStats> markers;

  Map<String, dynamic> toJson() => {
    'scene': scene.label,
    'frames': frames,
    'fps': round1(fps),
    'motionSec': round1(motionUs / 1e6),
    'slowFramePct': round1(slowPct * 100),
    'slowFrames': slowFrames,
    'buildOverruns': buildOverruns,
    'uiOverruns': uiOverruns,
    'bothOverruns': bothOverruns,
    'previousWaitSamples': previousWaitSamples,
    'isolatedSlowFrames': isolatedSlowFrames,
    'slowRuns': slowRuns,
    'rasterOverruns': rasterOverruns,
    'waitFrames': waitFrames,
    'waitOnlyFrames': waitOnlyFrames,
    'slowAfterWait': slowAfterWait,
    'longestSlowRun': longestSlowRun,
    'estimatedMissedFrames': estimatedMissed,
    'rasterWaitMs': rasterWait.toJson(),
    'totalMs': total.toJson(),
    if (scene.operation case final op?) ...{
      'action': op.action.name,
      if (op.mode != null) 'sidebarMode': op.mode!.name,
    },
    'markers': {for (final e in markers.entries) e.key.name: e.value.toJson()},
    'frozenFrames': frozenFrames,
    'buildMs': build.toJson(),
    'rasterMs': raster.toJson(),
  };
}

/// Late frames close together, which the user feels as one hitch.
class JankIncident {
  JankIncident(this.worst) : startMs = worst.atMs, endMs = worst.atMs;

  JankIncident._snapshot(this.startMs, this.worst) : endMs = startMs;

  final int startMs;
  int endMs;
  int slowFrames = 0;
  int droppedFrames = 0;
  FrameSample worst;
  int longestSlowRun = 0;
  double longestRunMissedMs = 0;
  double _runMissedMs = 0;
  double maxTotalMs = 0;
  double maxCostPeriods = 0;

  JankIncident snapshot() => JankIncident._snapshot(startMs, worst)
    ..endMs = endMs
    ..slowFrames = slowFrames
    ..droppedFrames = droppedFrames
    ..longestSlowRun = longestSlowRun
    ..longestRunMissedMs = longestRunMissedMs
    ..maxTotalMs = maxTotalMs
    ..maxCostPeriods = maxCostPeriods;

  void _add(FrameSample frame, int run) {
    final missed = frame.estimatedMissed;
    if (run == 1) _runMissedMs = 0;
    _runMissedMs += missed * frame.budgetMs;
    longestRunMissedMs = math.max(longestRunMissedMs, _runMissedMs);
    maxCostPeriods = math.max(maxCostPeriods, frame.costMs / frame.budgetMs);
    maxTotalMs = math.max(maxTotalMs, frame.totalMs);
    longestSlowRun = math.max(longestSlowRun, run);
    endMs = math.max(endMs, frame.atMs + frame.totalMs.ceil());
    slowFrames++;
    droppedFrames += missed;
    if (frame.costMs > worst.costMs) worst = frame;
  }

  Map<String, dynamic> toJson() => {
    'atSec': round1(startMs / 1000),
    'durationMs': endMs - startMs,
    'startMs': startMs,
    'endMs': endMs,
    'longestSlowRun': longestSlowRun,
    'estimatedMissedFrames': droppedFrames,
    'scene': worst.scene.label,
    if (worst.messages != null) 'messages': worst.messages,
    'slowFrames': slowFrames,
    'droppedFrames': droppedFrames,
    'bound': worst.bound.name,
    'maxTotalMs': round1(maxTotalMs),
    'worstFrame': {
      'budgetMs': worst.budgetMs,
      'costMs': worst.costMs,
      'atMs': worst.atMs,
      'frameNumber': worst.frameNumber,
      'rasterWaitMs': round1(worst.rasterWaitMs),
      if (worst.previousWaitMs != null)
        'previousWaitMs': round1(worst.previousWaitMs!),
      if (worst.previousCaptures.isNotEmpty)
        'previousCaptures': [for (final c in worst.previousCaptures) c.name],
      ...?worst.trace?.toJson(),
      'delayMs': round1(worst.delayMs),
      'buildMs': round1(worst.buildMs),
      'rasterMs': round1(worst.rasterMs),
      'totalMs': round1(worst.totalMs),
    },
  };
}

/// A stretch of non-stop drawing while nothing was going on.
class IdleRun {
  IdleRun(this.scene, this.startMs) : endMs = startMs;

  final PerfScene scene;
  final int startMs;
  int endMs;
  int frames = 0;

  int get durationMs => endMs - startMs;
}

/// Subscribes to Flutter's frame timings and keeps streaming statistics.
///
/// Distributions are accumulated into [Histogram]s and lists are capped, so
/// memory stays bounded however long the monitor runs.
class FrameCollector {
  FrameCollector({int Function()? clock}) : _clock = clock ?? _engineNowUs;

  /// Frozen-frame threshold, aligned with Firebase Performance.
  static const double frozenMs = 700;

  /// About 30 seconds at 120Hz, exported frame by frame.
  static const int _frameCapacity = 3600;
  static const int _incidentCapacity = 300;
  static const int _sceneCapacity = 60;

  /// Late frames this close together belong to the same incident.
  static const int _incidentGapMs = 300;

  /// Shorter idle drawing is an ordinary animation finishing.
  static const int _idleRunMs = 3000;

  /// Cheap frames up to this far apart (plus one refresh period) still count as
  /// continuous motion, so a single dropped frame does.
  static const double _continuousGapMs = 20;

  /// How much motion [liveFps] averages over, and the least it needs.
  static const int _fpsWindowUs = 1000000;
  static const int _minActiveUs = 100000;

  /// Release builds report frames up to a second late, so motion only counts as
  /// over well after that.
  static const int _idleAfterUs = 2000000;

  /// Microseconds on the engine clock that stamps [FrameTiming]s.
  final int Function() _clock;

  final ListQueue<FrameSample> _frames = ListQueue();
  final ListQueue<JankIncident> _incidents = ListQueue();
  final List<IdleRun> _idleRuns = [];
  final Map<PerfScene, SceneStats> _scenes = {};

  int _epochUs = 0;
  double _budgetMs = 1000 / 60;
  JankIncident? _incident;
  IdleRun? _idleRun;

  final ListQueue<({int vsyncUs, int gapUs})> _gaps = ListQueue();
  int? _lastVsyncUs;
  double _lastTotalMs = 0;
  double _fps = 0;

  /// Session start on the engine clock, in microseconds.
  int get epochUs => _epochUs;

  /// Current time on the engine clock, in microseconds.
  int nowUs() => _clock();

  int get elapsedMs => toSessionMs(_clock());

  int toSessionMs(int us) => (us - _epochUs) ~/ 1000;

  double get budgetMs => _budgetMs;

  /// The per-frame budget, `1000 / refreshRate`.
  set budgetMs(double value) {
    if (value > 0) _budgetMs = value;
  }

  Iterable<FrameSample> get frames => _frames;
  Iterable<JankIncident> get incidents => _incidents;
  Iterable<SceneStats> get scenes => _scenes.values;
  Iterable<IdleRun> get idleRuns => [
    ..._idleRuns,
    if (_idleRun case final run? when run.durationMs >= _idleRunMs) run,
  ];

  int _frameCount = 0;
  int _slowFrames = 0;
  int _waitFrames = 0;
  int _slowRun = 0;
  int _isolatedSlowFrames = 0;
  int _slowRuns = 0;
  int _longestSlowRun = 0;
  int _estimatedMissed = 0;
  int _unmatchedFrames = 0;
  int _omittedCaptures = 0;
  double? _firstBudgetMs;
  bool _mixed = false;

  int get isolatedSlowFrames => _isolatedSlowFrames;
  int get slowRuns => _slowRuns;
  int get longestSlowRun => _longestSlowRun;
  int get estimatedMissed => _estimatedMissed;
  int get unmatchedFrames => _unmatchedFrames;
  int get omittedCaptures => _omittedCaptures;
  double? get firstBudgetMs => _firstBudgetMs;
  bool get hasMixedBudgets =>
      _mixed ||
      (_firstBudgetMs != null &&
          (1000 / _firstBudgetMs! - 1000 / budgetMs).abs() > 0.5);
  int _evictedScenes = 0;
  int _incidentCount = 0;
  int get frameCount => _frameCount;
  int get slowFrames => _slowFrames;
  int get waitFrames => _waitFrames;
  int get evictedScenes => _evictedScenes;
  int get incidentCount => _incidentCount;

  double get slowPct {
    final total = frameCount;
    if (total == 0) return 0;
    return _slowFrames / total;
  }

  void reset(double budgetMs) {
    this.budgetMs = budgetMs;
    _frameCount = _slowFrames = _waitFrames = _slowRun = _evictedScenes =
        _incidentCount = 0;
    _isolatedSlowFrames = _slowRuns = _longestSlowRun = _estimatedMissed = 0;
    _unmatchedFrames = _omittedCaptures = 0;
    _firstBudgetMs = null;
    _mixed = false;
    _frames.clear();
    _incidents.clear();
    _idleRuns.clear();
    _scenes.clear();
    _incident = null;
    _idleRun = null;
    _gaps.clear();
    _lastVsyncUs = null;
    _lastTotalMs = 0;
    _fps = 0;
    _epochUs = _clock();
  }

  /// 优先按引擎帧号取绘制时的上下文，未命中时只回查该帧开始构建的时刻。
  void addTimings(
    List<FrameTiming> timings,
    PerfContext Function(int atUs) contextAt, {
    PerfTraceLog? traces,
  }) {
    for (final t in timings) {
      final vsyncUs = t.timestampInMicroseconds(FramePhase.vsyncStart);
      final trace = traces?.take(t.frameNumber);
      if (vsyncUs < _epochUs) continue;
      final buildUs = t.timestampInMicroseconds(FramePhase.buildStart);
      var context = trace?.context ?? contextAt(buildUs);
      // 最后一次进度更新和结束通知可在同一帧。帧间松手只覆盖紧随其后
      // 一次构建，按开始时刻判断，避免慢构建本身让归因失效。
      if (trace != null && trace.finishingAction != null) {
        final end = trace.actionEndedUs;
        if (end == null ||
            (end <= buildUs && buildUs - end <= trace.budgetMs * 1000)) {
          context = context.copyWith(operation: trace.finishingAction);
        }
      }
      if (!context.isForeground) continue;
      if (traces != null && trace == null) _unmatchedFrames++;
      _omittedCaptures += trace?.omittedCaptures ?? 0;
      final budget = trace?.budgetMs ?? _budgetMs;
      _firstBudgetMs ??= budget;
      if ((1000 / _firstBudgetMs! - 1000 / budget).abs() > 0.5) _mixed = true;
      final previous = _frames.lastOrNull;
      final intervalUs = vsyncUs - (_lastVsyncUs ?? vsyncUs);
      final sameSegment =
          traces == null ||
          (trace != null && previous?.trace?.segment == trace.segment);
      final adjacent =
          previous != null &&
          sameSegment &&
          previous.scene.route == context.route &&
          (t.frameNumber < 0 || previous.frameNumber + 1 == t.frameNumber) &&
          intervalUs > 0 &&
          intervalUs <=
              (math.max(_lastTotalMs, _continuousGapMs) + previous.budgetMs) *
                  1000;
      final rasterWaitUs =
          t.timestampInMicroseconds(FramePhase.rasterStart) -
          t.timestampInMicroseconds(FramePhase.buildFinish);
      final transition = context.transitionUs;
      final switchedDuringBuild =
          transition != null &&
          transition > buildUs &&
          transition <= t.timestampInMicroseconds(FramePhase.buildFinish);
      final frame = FrameSample(
        atMs: toSessionMs(vsyncUs),
        atUs: vsyncUs - _epochUs,
        frameNumber: t.frameNumber,
        rasterWaitMs: math.max(0, rasterWaitUs) / 1000,
        budgetMs: budget,
        trace: trace,
        previousWaitMs: adjacent ? previous.rasterWaitMs : null,
        previousCaptures: adjacent && previous.trace != null
            ? previous.trace!.counts.keys
                  .where((m) => m.isCapture)
                  .toList(growable: false)
            : const [],
        delayMs: _ms(t.vsyncOverhead),
        buildMs: _ms(t.buildDuration),
        rasterMs: _ms(t.rasterDuration),
        totalMs: _ms(t.totalSpan),
        scene: context.sceneAt(switchedDuringBuild ? transition : buildUs),
        messages: context.messages,
      );
      _push(_frames, frame, _frameCapacity);
      _frameCount++;
      if (!sameSegment || previous?.scene != frame.scene) _incident = null;
      if (adjacent && previous.trace != null) {
        final lastStats = _scenes[previous.scene];
        for (final marker in previous.trace!.counts.keys) {
          final stat = lastStats?.markers[marker];
          if (stat == null) continue;
          stat.nextFrameSamples++;
          if (frame.isSlow) stat.nextSlowFrames++;
        }
      }

      if (_scenes.length >= _sceneCapacity &&
          !_scenes.containsKey(frame.scene)) {
        final least = _scenes.values
            .reduce((a, b) => a.frames <= b.frames ? a : b)
            .scene;
        _scenes.remove(least);
        _evictedScenes++;
      }
      final stats = _scenes[frame.scene] ??= SceneStats(frame.scene);
      stats.frames++;
      stats._build.add(frame.buildMs);
      stats._raster.add(frame.rasterMs);
      stats._wait.add(frame.rasterWaitMs);
      stats._total.add(frame.totalMs);
      if (frame.totalMs >= frozenMs) stats.frozenFrames++;
      if (frame.hasLongWait) {
        _waitFrames++;
        stats.waitFrames++;
        stats.maxWaitPeriods = math.max(
          stats.maxWaitPeriods,
          frame.rasterWaitMs / budget,
        );
        if (!frame.isSlow) stats.waitOnlyFrames++;
      }
      if (trace != null) {
        for (final e in trace.counts.entries) {
          (stats.markers[e.key] ??= MarkerStats()).record(
            e.value,
            frame.atMs,
            slow: frame.isSlow,
            waited: frame.hasLongWait,
          );
        }
        for (final capture in trace.captures) {
          final stat = stats.markers[capture.marker]!;
          stat.recordCapture(capture.atUs, capture.syncUs, capture.pixels);
        }
      }
      if (frame.isSlow) {
        _slowFrames++;
        stats.slowFrames++;
        final isUiOverBudget = frame._blockedMs + frame.buildMs > budget;
        if (frame.buildMs > budget) stats.buildOverruns++;
        if (isUiOverBudget) stats.uiOverruns++;
        if (frame.rasterMs > budget) {
          stats.rasterOverruns++;
          if (isUiOverBudget) stats.bothOverruns++;
        }
        if (adjacent) {
          stats.previousWaitSamples++;
          if (previous.hasLongWait) stats.slowAfterWait++;
        }
        stats.estimatedMissed += frame.estimatedMissed;
        _estimatedMissed += frame.estimatedMissed;
        final consecutive =
            adjacent &&
            previous.isSlow &&
            previous.scene == frame.scene &&
            intervalUs <= (previous.costMs + 1.25 * previous.budgetMs) * 1000;
        _slowRun = consecutive ? _slowRun + 1 : 1;
        if (_slowRun == 1) {
          _isolatedSlowFrames++;
          stats.isolatedSlowFrames++;
        } else if (_slowRun == 2) {
          _isolatedSlowFrames--;
          stats.isolatedSlowFrames--;
          _slowRuns++;
          stats.slowRuns++;
        }
        _longestSlowRun = math.max(_longestSlowRun, _slowRun);
        stats.longestSlowRun = math.max(stats.longestSlowRun, _slowRun);
        _trackIncident(frame);
      } else {
        _slowRun = 0;
      }
      if (!sameSegment) {
        _lastVsyncUs = null;
        _gaps.clear();
      }
      final gapUs = _trackGap(vsyncUs, frame.totalMs, budget);
      if (gapUs != null && previous?.scene == frame.scene) {
        stats.motionFrames++;
        stats.motionUs += gapUs;
      }
      _trackIdleRun(frame, continuous: gapUs != null);
    }
  }

  void _trackIncident(FrameSample frame) {
    var incident = _incident;
    if (incident == null ||
        frame.atMs - incident.endMs > _incidentGapMs ||
        frame.scene != incident.worst.scene) {
      _incidentCount++;
      incident = _incident = JankIncident(frame);
      _push(_incidents, incident, _incidentCapacity);
    }
    incident._add(frame, _slowRun);
  }

  void _trackIdleRun(FrameSample frame, {required bool continuous}) {
    final run = _idleRun;
    if (continuous && run != null && run.scene == frame.scene) {
      run
        ..endMs = frame.atMs
        ..frames += 1;
      return;
    }
    if (run != null && run.durationMs >= _idleRunMs) _idleRuns.add(run);
    if (_idleRuns.length > 50) _idleRuns.removeAt(0);
    _idleRun = frame.scene.isQuiet ? IdleRun(frame.scene, frame.atMs) : null;
  }

  /// Average build/raster over the last second of frames, for the live gauge.
  ({double buildMs, double rasterMs, double waitMs}) get liveCost {
    if (_frames.isEmpty) return (buildMs: 0, rasterMs: 0, waitMs: 0);
    final from = _frames.last.atMs - 1000;
    var build = 0.0;
    var raster = 0.0;
    var wait = 0.0;
    var count = 0;
    for (var i = _frames.length - 1; i >= 0 && count < 240; i--) {
      final f = _frames.elementAt(i);
      if (f.atMs < from) break;
      build += f.buildMs;
      raster += f.rasterMs;
      wait += f.rasterWaitMs;
      count++;
    }
    return (
      buildMs: build / count,
      rasterMs: raster / count,
      waitMs: wait / count,
    );
  }

  /// Frame rate while the app was last animating, plus whether it is idle now.
  /// `fps` is 0 until there has been any continuous motion.
  ///
  /// Counting frames per wall-clock second is useless here. Flutter renders on
  /// demand, so a still screen or a short swipe reads low without any jank, and
  /// release builds deliver timings about once a second, so a window anchored
  /// to *now* swings even at a perfectly steady rate. Measuring the gaps
  /// between consecutive frames avoids both.
  ({double fps, bool idle}) liveFps() => (
    fps: _fps,
    idle: _gaps.isEmpty || _clock() - _gaps.last.vsyncUs > _idleAfterUs,
  );

  /// Returns the gap to the previous frame if the two belong to the same
  /// motion.
  int? _trackGap(int vsyncUs, double totalMs, double budget) {
    final last = _lastVsyncUs;
    final lastTotalMs = _lastTotalMs;
    _lastVsyncUs = vsyncUs;
    _lastTotalMs = totalMs;
    if (last == null) return null;
    final gapUs = vsyncUs - last;
    // A longer gap means nothing needed drawing, unless the previous frame was
    // itself still running for that long.
    final busyMs = math.max(lastTotalMs, _continuousGapMs);
    if (gapUs <= 0 || gapUs > (busyMs + budget) * 1000) return null;

    _gaps.addLast((vsyncUs: vsyncUs, gapUs: gapUs));
    while (_gaps.length > 512 || _gaps.first.vsyncUs < vsyncUs - _fpsWindowUs) {
      _gaps.removeFirst();
    }
    final activeUs = _gaps.fold(0, (sum, g) => sum + g.gapUs);
    if (activeUs >= _minActiveUs) _fps = _gaps.length * 1e6 / activeUs;
    return gapUs;
  }

  static void _push<T>(ListQueue<T> queue, T value, int capacity) {
    queue.addLast(value);
    if (queue.length > capacity) queue.removeFirst();
  }

  static double _ms(Duration d) => d.inMicroseconds / 1000.0;

  static int _engineNowUs() => Timeline.now;
}
