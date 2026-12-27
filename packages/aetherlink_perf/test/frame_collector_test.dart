import 'dart:ui' show FrameTiming;

import 'package:aetherlink_perf/aetherlink_perf.dart';
import 'package:aetherlink_perf/src/frame_collector.dart';
import 'package:flutter_test/flutter_test.dart';

const int _epochUs = 1000000000;

/// A frame whose vsync lands [atMs] after the collector epoch, with the UI
/// and raster threads pipelined (raster starts right after build).
FrameTiming _frame({
  required int atMs,
  required double buildMs,
  required double rasterMs,
  double gapMs = 0,
}) {
  final vsync = _epochUs + atMs * 1000;
  final buildEnd = vsync + (buildMs * 1000).round();
  final rasterStart = buildEnd + (gapMs * 1000).round();
  final rasterEnd = rasterStart + (rasterMs * 1000).round();
  return FrameTiming(
    vsyncStart: vsync,
    buildStart: vsync,
    buildFinish: buildEnd,
    rasterStart: rasterStart,
    rasterFinish: rasterEnd,
    rasterFinishWallTime: rasterEnd,
  );
}

FrameCollector _collector({int nowMs = 0}) {
  var now = _epochUs;
  final c = FrameCollector(warmupMs: 0, clock: () => now);
  c.reset(1000 / 120);
  now = _epochUs + nowMs * 1000;
  return c;
}

PerfContext _none(int _) => PerfContext.empty;

void main() {
  test('pipelined build + raster within budget is not slow at 120Hz', () {
    final c = _collector();
    // 5ms + 5ms: totalSpan 10ms > 8.33ms budget, but neither thread overruns.
    c.addTimings([_frame(atMs: 10, buildMs: 5, rasterMs: 5)], _none);
    final agg = c.aggregate();
    expect(agg.frameCount, 1);
    expect(agg.slowPct, 0);
    expect(agg.severePct, 0);
    expect(agg.total.max, closeTo(10, 0.5));
    expect(c.jankEvents(), isEmpty);
  });

  test('slow and severe tiers use the slower thread', () {
    final c = _collector();
    c.addTimings([
      _frame(atMs: 10, buildMs: 9, rasterMs: 2),
      _frame(atMs: 30, buildMs: 2, rasterMs: 17),
      _frame(atMs: 50, buildMs: 3, rasterMs: 3),
      _frame(atMs: 70, buildMs: 4, rasterMs: 4),
    ], _none);
    final agg = c.aggregate();
    expect(agg.slowPct, 0.5);
    expect(agg.severePct, 0.25);
    final jank = c.jankEvents();
    expect(jank.map((e) => e.verdict), [Bottleneck.ui, Bottleneck.raster]);
  });

  test('frozen frames still use totalSpan', () {
    final c = _collector();
    c.addTimings(
      [_frame(atMs: 10, buildMs: 5, rasterMs: 5, gapMs: 800)],
      _none,
    );
    expect(c.aggregate().frozen, 1);
  });

  test('frames are placed by their own vsync, not the batch arrival', () {
    final c = FrameCollector(warmupMs: 100, clock: () => _epochUs);
    c.reset(1000 / 60);
    c.addTimings([
      _frame(atMs: 50, buildMs: 20, rasterMs: 1),
      _frame(atMs: 150, buildMs: 20, rasterMs: 1),
    ], _none);
    expect(c.warmup().frameCount, 1);
    expect(c.aggregate().frameCount, 1);
    expect(c.jankEvents().map((e) => e.atMs), [50, 150]);
  });

  test('each frame is tagged with the context at its vsync', () {
    final c = _collector();
    final seen = <int>[];
    PerfContext contextAt(int us) {
      seen.add(us);
      return PerfContext(route: us < _epochUs + 100000 ? '/chat' : '/agent');
    }

    c.addTimings([
      _frame(atMs: 50, buildMs: 20, rasterMs: 1),
      _frame(atMs: 150, buildMs: 20, rasterMs: 1),
    ], contextAt);
    expect(seen, [_epochUs + 50000, _epochUs + 150000]);
    expect(c.jankEvents().map((e) => e.context.route), ['/chat', '/agent']);
  });

  test('frames from before the epoch are ignored', () {
    final c = _collector();
    c.addTimings([_frame(atMs: -5, buildMs: 20, rasterMs: 1)], _none);
    expect(c.aggregate().frameCount, 0);
    expect(c.warmup().frameCount, 0);
  });

  group('liveFps', () {
    const period = 1000 / 120;

    /// Replays [frames] (vsync ms) the way a release engine reports them, about
    /// once a second or every 100 frames, and samples the gauge twice a second.
    List<({double fps, bool idle})> replay(
      List<double> frames, {
      double Function(double atMs)? buildMs,
      int untilMs = 8000,
    }) {
      var now = _epochUs;
      final c = FrameCollector(warmupMs: 0, clock: () => now)
        ..reset(period);
      final readings = <({double fps, bool idle})>[];
      final pending = <FrameTiming>[];
      var next = 0;
      int? due;
      for (var ms = 0; ms < untilMs; ms++) {
        now = _epochUs + ms * 1000;
        while (next < frames.length && frames[next] <= ms) {
          final at = frames[next++];
          final vsync = _epochUs + (at * 1000).round();
          final built = vsync + ((buildMs?.call(at) ?? 2) * 1000).round();
          pending.add(FrameTiming(
            vsyncStart: vsync,
            buildStart: vsync,
            buildFinish: built,
            rasterStart: built,
            rasterFinish: built + 3000,
            rasterFinishWallTime: built + 3000,
          ));
          due ??= ms + 1000;
        }
        if (due != null && (ms >= due || pending.length >= 100)) {
          c.addTimings(pending, _none);
          pending.clear();
          due = null;
        }
        if (ms % 500 == 250) readings.add(c.liveFps());
      }
      return readings;
    }

    test('holds steady through late, batched reports', () {
      for (final hz in [60, 90, 120]) {
        final readings = replay([
          for (var t = 0.0; t < 8000; t += 1000 / hz) t,
        ]);
        for (final r in readings.skip(3)) {
          expect(r.fps, closeTo(hz, 1));
          expect(r.idle, isFalse);
        }
      }
    });

    test('short swipes read their own rate, not the idle time around them', () {
      final readings = replay([
        for (var s = 0; s < 3; s++)
          for (var t = 0.0; t < 400; t += period) s * 2500 + t,
      ], untilMs: 10000);
      for (final r in readings.skip(3)) {
        expect(r.fps, closeTo(120, 1));
      }
      expect(readings.last.idle, isTrue);
    });

    test('isolated frames, such as the overlay refreshing itself, are ignored',
        () {
      final readings = replay([for (var t = 250.0; t < 8000; t += 500) t]);
      expect(readings.map((r) => r.fps), everyElement(0));
      expect(readings.map((r) => r.idle), everyElement(isTrue));
    });

    test('slow frames pull the reading down', () {
      // Every frame takes 40ms to build, so the next one lands 5 periods later.
      final readings = replay(
        [for (var t = 0.0; t < 8000; t += period * 5) t],
        buildMs: (_) => 40,
      );
      expect(readings.last.fps, closeTo(24, 1));
      expect(readings.last.idle, isFalse);
    });

    test('a freeze in the middle of motion counts', () {
      final readings = replay(
        [
          for (var t = 0.0; t < 5000; t += period) t,
          for (var t = 5500.0; t < 6000; t += period) t,
        ],
        buildMs: (at) => at > 4990 && at < 5000 ? 495 : 2,
      );
      expect(
        readings.map((r) => r.fps).reduce((a, b) => a < b ? a : b),
        lessThan(80),
      );
    });

    test('reset clears the reading', () {
      final c = _collector();
      c.addTimings([
        for (var i = 0; i < 60; i++)
          _frame(atMs: i * 8, buildMs: 2, rasterMs: 2),
      ], _none);
      expect(c.liveFps().fps, closeTo(125, 1));
      c.reset(period);
      expect(c.liveFps(), (fps: 0.0, idle: true));
    });
  });
}
