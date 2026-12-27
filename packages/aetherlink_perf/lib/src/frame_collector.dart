import 'dart:collection' show ListQueue;
import 'dart:developer' show Timeline;
import 'dart:math' as math;
import 'dart:ui' show FramePhase, FrameTiming;

import 'histogram.dart';
import 'models/perf_context.dart';
import 'models/perf_models.dart';

/// One captured frame.
class FrameSample {
  const FrameSample({
    required this.atMs,
    required this.delayMs,
    required this.buildMs,
    required this.rasterMs,
    required this.totalMs,
    required this.scene,
    this.messages,
  });

  /// Milliseconds from the session start to the frame's vsync.
  final int atMs;

  /// Vsync to build start: time the UI thread spent finishing something else.
  final double delayMs;
  final double buildMs;
  final double rasterMs;
  final double totalMs;
  final PerfScene scene;
  final int? messages;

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
  int frames = 0;
  int slowFrames = 0;
  int frozenFrames = 0;
  int motionFrames = 0;
  int motionUs = 0;

  Stat get build => _build.toStat();
  Stat get raster => _raster.toStat();
  double get slowPct => frames == 0 ? 0 : slowFrames / frames;

  /// Frame rate while frames were coming continuously, 0 if they never were.
  double get fps => motionUs == 0 ? 0 : motionFrames * 1e6 / motionUs;

  Map<String, dynamic> toJson() => {
    'scene': scene.label,
    'frames': frames,
    'fps': round1(fps),
    'motionSec': round1(motionUs / 1e6),
    'slowFramePct': round1(slowPct * 100),
    'frozenFrames': frozenFrames,
    'buildMs': build.toJson(),
    'rasterMs': raster.toJson(),
  };
}

/// Late frames close together, which the user feels as one hitch.
class JankIncident {
  JankIncident(this.worst) : startMs = worst.atMs, endMs = worst.atMs;

  final int startMs;
  int endMs;
  int slowFrames = 0;
  int droppedFrames = 0;
  FrameSample worst;

  void _add(FrameSample frame, double budgetMs) {
    endMs = math.max(endMs, frame.atMs + frame.costMs.ceil());
    slowFrames++;
    droppedFrames += (frame.costMs / budgetMs).ceil() - 1;
    if (frame.costMs > worst.costMs) worst = frame;
  }

  Map<String, dynamic> toJson() => {
    'atSec': round1(startMs / 1000),
    'durationMs': endMs - startMs,
    'scene': worst.scene.label,
    if (worst.messages != null) 'messages': worst.messages,
    'slowFrames': slowFrames,
    'droppedFrames': droppedFrames,
    'bound': worst.bound.name,
    'worstFrame': {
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
  static const int _idleRunMs = 10000;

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

  int get frameCount => _scenes.values.fold(0, (sum, s) => sum + s.frames);

  double get slowPct {
    final total = frameCount;
    if (total == 0) return 0;
    return _scenes.values.fold(0, (sum, s) => sum + s.slowFrames) / total;
  }

  void reset(double budgetMs) {
    this.budgetMs = budgetMs;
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

  /// Ingests a batch of [FrameTiming]s (the signature of
  /// `WidgetsBinding.addTimingsCallback`). Batches arrive late and coalesced,
  /// so each frame is placed by its own vsync and tagged with [contextAt] that
  /// instant (engine-clock microseconds).
  void addTimings(
    List<FrameTiming> timings,
    PerfContext Function(int vsyncUs) contextAt,
  ) {
    for (final t in timings) {
      final vsyncUs = t.timestampInMicroseconds(FramePhase.vsyncStart);
      if (vsyncUs < _epochUs) continue;
      final context = contextAt(vsyncUs);
      final frame = FrameSample(
        atMs: toSessionMs(vsyncUs),
        delayMs: _ms(t.vsyncOverhead),
        buildMs: _ms(t.buildDuration),
        rasterMs: _ms(t.rasterDuration),
        totalMs: _ms(t.totalSpan),
        scene: context.sceneAt(vsyncUs),
        messages: context.messages,
      );
      _push(_frames, frame, _frameCapacity);

      if (_scenes.length >= _sceneCapacity &&
          !_scenes.containsKey(frame.scene)) {
        final least = _scenes.values
            .reduce((a, b) => a.frames <= b.frames ? a : b)
            .scene;
        _scenes.remove(least);
      }
      final stats = _scenes[frame.scene] ??= SceneStats(frame.scene);
      stats.frames++;
      stats._build.add(frame.buildMs);
      stats._raster.add(frame.rasterMs);
      if (frame.totalMs > frozenMs) stats.frozenFrames++;
      if (frame.costMs > _budgetMs) {
        stats.slowFrames++;
        _trackIncident(frame);
      }
      final gapUs = _trackGap(vsyncUs, frame.totalMs);
      if (gapUs != null) {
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
        frame.scene.route != incident.worst.scene.route) {
      incident = _incident = JankIncident(frame);
      _push(_incidents, incident, _incidentCapacity);
    }
    incident._add(frame, _budgetMs);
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
  ({double buildMs, double rasterMs}) get liveCost {
    if (_frames.isEmpty) return (buildMs: 0, rasterMs: 0);
    final from = _frames.last.atMs - 1000;
    var build = 0.0;
    var raster = 0.0;
    var count = 0;
    for (var i = _frames.length - 1; i >= 0 && count < 240; i--) {
      final f = _frames.elementAt(i);
      if (f.atMs < from) break;
      build += f.buildMs;
      raster += f.rasterMs;
      count++;
    }
    return (buildMs: build / count, rasterMs: raster / count);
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
  int? _trackGap(int vsyncUs, double totalMs) {
    final last = _lastVsyncUs;
    final lastTotalMs = _lastTotalMs;
    _lastVsyncUs = vsyncUs;
    _lastTotalMs = totalMs;
    if (last == null) return null;
    final gapUs = vsyncUs - last;
    // A longer gap means nothing needed drawing, unless the previous frame was
    // itself still running for that long.
    final busyMs = math.max(lastTotalMs, _continuousGapMs);
    if (gapUs <= 0 || gapUs > (busyMs + _budgetMs) * 1000) return null;

    _gaps.addLast((vsyncUs: vsyncUs, gapUs: gapUs));
    while (_gaps.first.vsyncUs < vsyncUs - _fpsWindowUs) {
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
