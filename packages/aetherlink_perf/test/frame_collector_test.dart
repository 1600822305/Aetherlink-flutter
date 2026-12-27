import 'dart:ui' show FrameTiming;

import 'package:aetherlink_perf/aetherlink_perf.dart';
import 'package:aetherlink_perf/src/frame_collector.dart';
import 'package:flutter_test/flutter_test.dart';

const int _epochUs = 1000000000;

/// A frame whose vsync lands [atMs] after the session start, with the UI and
/// raster threads pipelined (raster starts right after build).
FrameTiming _frame({
  required double atMs,
  double delayMs = 0,
  double buildMs = 2,
  double rasterMs = 2,
  double gapMs = 0,
}) {
  int us(double ms) => (ms * 1000).round();
  final vsync = _epochUs + us(atMs);
  final buildStart = vsync + us(delayMs);
  final buildEnd = buildStart + us(buildMs);
  final rasterStart = buildEnd + us(gapMs);
  final rasterEnd = rasterStart + us(rasterMs);
  return FrameTiming(
    vsyncStart: vsync,
    buildStart: buildStart,
    buildFinish: buildEnd,
    rasterStart: rasterStart,
    rasterFinish: rasterEnd,
    rasterFinishWallTime: rasterEnd,
  );
}

FrameCollector _collector() =>
    FrameCollector(clock: () => _epochUs)..reset(1000 / 120);

PerfContext _none(int _) => PerfContext.empty;

void main() {
  test('pipelined build + raster within budget is not slow at 120Hz', () {
    // 5ms + 5ms: totalSpan 10ms > 8.33ms budget, but neither thread overruns.
    final c = _collector()
      ..addTimings([_frame(atMs: 10, buildMs: 5, rasterMs: 5)], _none);
    expect(c.frameCount, 1);
    expect(c.slowPct, 0);
    expect(c.incidents, isEmpty);
  });

  test('a late frame is blamed on whatever held it up', () {
    final c = _collector()
      ..addTimings([
        _frame(atMs: 0, buildMs: 30),
        _frame(atMs: 1000, rasterMs: 30),
        _frame(atMs: 2000, delayMs: 30),
        // Waking the UI thread normally takes a moment.
        _frame(atMs: 3000, delayMs: 3, buildMs: 6),
      ], _none);
    expect(
      c.incidents.map((i) => i.worst.bound),
      [FrameBound.build, FrameBound.raster, FrameBound.blocked],
    );
  });

  test('late frames close together are one incident', () {
    final c = _collector()
      ..addTimings([
        _frame(atMs: 100, buildMs: 20),
        _frame(atMs: 130, buildMs: 40),
        _frame(atMs: 180, buildMs: 20),
        _frame(atMs: 900, buildMs: 20),
      ], _none);
    expect(c.incidents.map((i) => i.slowFrames), [3, 1]);
    expect(c.incidents.first.worst.buildMs, 40);
    expect(c.incidents.first.droppedFrames, 2 + 4 + 2);
  });

  test('statistics are kept per scene', () {
    final c = _collector()
      ..addTimings([
        for (var i = 0; i < 10; i++) _frame(atMs: i * 8, buildMs: 20),
        for (var i = 0; i < 30; i++) _frame(atMs: 200 + i * 8),
      ], (us) => PerfContext(route: '/chat', scrolling: us < _epochUs + 100000));
    final byLabel = {for (final s in c.scenes) s.scene.label: s};
    expect(byLabel['/chat · 滚动']!.slowPct, 1);
    expect(byLabel['/chat · 无操作']!.slowPct, 0);
    expect(byLabel['/chat · 无操作']!.frames, 30);
  });

  test('frames just after a page change count as opening it', () {
    final c = _collector()
      ..addTimings([
        _frame(atMs: 50),
        _frame(atMs: 400),
        _frame(atMs: 1500),
      ], (us) => const PerfContext(route: '/a', transitionUs: _epochUs + 100000));
    expect(
      c.frames.map((f) => f.scene.activity),
      ['无操作', '切换页面', '无操作'],
    );
  });

  test('non-stop drawing with nothing going on is recorded', () {
    final c = _collector()
      ..addTimings(
        [for (var t = 0; t < 12000; t += 16) _frame(atMs: t.toDouble())],
        _none,
      );
    expect(c.idleRuns.single.durationMs, greaterThan(11000));

    final busy = _collector()
      ..addTimings(
        [for (var t = 0; t < 12000; t += 16) _frame(atMs: t.toDouble())],
        (_) => const PerfContext(streaming: true),
      );
    expect(busy.idleRuns, isEmpty);
  });

  test('frames from before the session are ignored', () {
    final c = _collector()..addTimings([_frame(atMs: -5)], _none);
    expect(c.frameCount, 0);
  });

  test('memory stays bounded however long it runs', () {
    final c = _collector();
    for (var i = 0; i < 20000; i++) {
      c.addTimings(
        [_frame(atMs: i * 500, buildMs: 30)],
        (_) => PerfContext(route: '/r${i % 200}'),
      );
    }
    expect(c.frames.length, lessThanOrEqualTo(3600));
    expect(c.incidents.length, lessThanOrEqualTo(300));
    expect(c.scenes.length, lessThanOrEqualTo(60));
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
      final c = FrameCollector(clock: () => now)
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
          _frame(atMs: i * 8),
      ], _none);
      expect(c.liveFps().fps, closeTo(125, 1));
      c.reset(period);
      expect(c.liveFps(), (fps: 0.0, idle: true));
    });
  });
}
