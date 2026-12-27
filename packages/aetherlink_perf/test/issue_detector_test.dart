import 'dart:ui' show FrameTiming;

import 'package:aetherlink_perf/aetherlink_perf.dart';
import 'package:aetherlink_perf/src/frame_collector.dart';
import 'package:aetherlink_perf/src/issue_detector.dart';
import 'package:aetherlink_perf/src/memory_collector.dart';
import 'package:aetherlink_perf/src/query_log.dart';
import 'package:aetherlink_perf/src/stall_detector.dart';
import 'package:aetherlink_perf/src/tree_scan.dart';
import 'package:flutter_test/flutter_test.dart';

const int _epochUs = 1000000000;
const double _period = 1000 / 120;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late int nowMs;
  late double rss;
  late FrameCollector frames;
  late QueryLog queries;
  late MemoryCollector memory;
  late StallDetector stalls;
  late PerfContext context;

  setUp(() {
    nowMs = 0;
    rss = 0;
    context = const PerfContext(route: '/chat');
    int clock() => _epochUs + nowMs * 1000;
    frames = FrameCollector(clock: clock)..reset(_period);
    queries = QueryLog();
    memory = MemoryCollector(readRssMb: () => rss);
    stalls = StallDetector(
      clock: clock,
      sceneAt: (us) => context.sceneAt(us).label,
    );
  });

  void frame(
    double atMs, {
    double delayMs = 0,
    double buildMs = 2,
    double rasterMs = 3,
  }) {
    final vsync = _epochUs + (atMs * 1000).round();
    final start = vsync + (delayMs * 1000).round();
    final built = start + (buildMs * 1000).round();
    final done = built + (rasterMs * 1000).round();
    frames.addTimings([
      FrameTiming(
        vsyncStart: vsync,
        buildStart: start,
        buildFinish: built,
        rasterStart: built,
        rasterFinish: done,
        rasterFinishWallTime: done,
      ),
    ], (_) => context);
  }

  void query(String sql, double atMs, {double ms = 1, int rows = 1}) =>
      queries.add(
        sql: sql,
        startUs: _epochUs + (atMs * 1000).round(),
        endUs: _epochUs + ((atMs + ms) * 1000).round(),
        rows: rows,
        scene: context.sceneAt(_epochUs + atMs.round() * 1000).label,
      );

  List<PerfIssue> detect([TreeScan? tree]) => const IssueDetector().detect(
        frames: frames,
        stalls: stalls.stalls,
        queries: queries,
        memory: memory,
        tree: tree,
      );

  test('smooth use reports nothing', () {
    context = const PerfContext(route: '/chat', scrolling: true);
    for (var t = 0.0; t < 8000; t += _period) {
      frame(t);
    }
    for (var i = 0; i < 40; i++) {
      query('SELECT * FROM topics WHERE id = ?', i * 200);
    }
    expect(detect(), isEmpty);
  });

  test('opening a very long session: one frozen build', () {
    context = const PerfContext(
      route: '/agent',
      messages: 300,
      transitionUs: _epochUs,
    );
    frame(100, buildMs: 3500);
    final issue = detect().single;
    expect(issue.severity, PerfSeverity.critical);
    expect(issue.title, '/agent · 切换页面 时卡死（构建）');
    expect(issue.evidence.join(), contains('300 条'));
  });

  test('dragging the sidebar over a full page: every frame paints slowly', () {
    context = const PerfContext(route: '/chat', touching: true);
    for (var i = 0; i < 40; i++) {
      frame(i * 25.0, rasterMs: 22);
    }
    final issue = detect().single;
    expect(issue.kind, PerfIssueKind.jank);
    expect(issue.title, '/chat · 触摸拖动 时卡顿（绘制）');
  });

  test('a run of mildly late frames ranks by how long it stuttered', () {
    context = const PerfContext(route: '/agent', transitionUs: _epochUs);
    for (var i = 0; i < 16; i++) {
      frame(i * 33.0, buildMs: 24);
    }
    expect(detect().single.severity, PerfSeverity.high);
  });

  test('many settings read at once: one queue, not many slow queries', () {
    for (var i = 0; i < 40; i++) {
      queries.add(
        sql: 'SELECT * FROM t${i % 4} WHERE key = ?',
        startUs: _epochUs,
        endUs: _epochUs + i * 6000,
        rows: 1,
        scene: '/ · 切换页面',
        ahead: i,
      );
    }
    final issue = detect().single;
    expect(issue.kind, PerfIssueKind.queryQueue);
    expect(issue.evidence.first, contains('40 条在等'));
    expect(issue.evidence.first, contains('4 种语句'));
  });

  test('loading message blocks one by one: a burst of small queries', () {
    for (var i = 0; i < 1200; i++) {
      query('SELECT * FROM blocks WHERE message_id = ?', i * 0.2, ms: 0.2);
    }
    final issue = detect().single;
    expect(issue.kind, PerfIssueKind.queryBurst);
    expect(issue.severity, PerfSeverity.high);
    expect(issue.title, contains('1200 次'));
  });

  test('searching by reading everything: slow query and the jank it causes',
      () {
    query('SELECT * FROM blocks', 0, ms: 420, rows: 20000);
    frame(430, delayMs: 380);
    final issues = detect();
    final slow = issues.firstWhere((i) => i.kind == PerfIssueKind.slowQuery);
    expect(slow.evidence.join(), contains('20000 行'));
    expect(slow.advice, contains('分页'));
    final jank = issues.firstWhere((i) => i.kind == PerfIssueKind.jank);
    expect(jank.title, contains('被其他任务占住'));
    expect(jank.evidence.join(), contains('SELECT * FROM blocks'));
  });

  test('work between frames that freezes input', () {
    stalls
      ..start()
      ..stop();
    nowMs = 900;
    stalls.beat();
    final issue = detect().single;
    expect(issue.kind, PerfIssueKind.stall);
    expect(issue.severity, PerfSeverity.critical);
    expect(issue.evidence.first, contains('800 毫秒'));
  });

  test('a stall caused by a slow frame is reported once, as jank', () {
    stalls
      ..start()
      ..stop();
    frame(50, buildMs: 850);
    nowMs = 900;
    stalls.beat();
    expect(detect().map((i) => i.kind), [PerfIssueKind.jank]);
  });

  test('half the refresh rate without slow frames points at the system', () {
    context = const PerfContext(route: '/chat', scrolling: true);
    for (var t = 0.0; t < 3000; t += _period * 2) {
      frame(t);
    }
    final issue = detect().single;
    expect(issue.kind, PerfIssueKind.lowFrameRate);
    expect(issue.evidence.single, contains('60 帧'));
  });

  test('a spinner that never stops', () {
    for (var t = 0.0; t < 40000; t += _period) {
      frame(t);
    }
    final issue = detect().single;
    expect(issue.kind, PerfIssueKind.idleRendering);
    expect(issue.severity, PerfSeverity.medium);
  });

  test('memory that keeps its garbage-collection saw-tooth is fine', () {
    for (var i = 0; i < 60; i++) {
      rss = 200 + (i % 6) * 40;
      memory.sample(i * 5000);
    }
    expect(detect(), isEmpty);
  });

  test('memory whose low point keeps rising is reported', () {
    for (var i = 0; i < 60; i++) {
      rss = 200 + i * 8 + (i % 6) * 40;
      memory.sample(i * 5000);
    }
    final issue = detect().single;
    expect(issue.kind, PerfIssueKind.memoryGrowth);
    expect(issue.severity, PerfSeverity.high);
  });

  test('oversized images and huge trees come from the scan', () {
    final kinds = detect(const TreeScan(
      elements: 40000,
      types: [(type: 'Text', count: 9000)],
      oversizedImages: [
        (width: 4000, height: 3000, shownWidth: 600, shownHeight: 450, mb: 46),
      ],
      tookMs: 5,
    )).map((i) => i.kind);
    expect(
      kinds,
      containsAll([PerfIssueKind.oversizedImage, PerfIssueKind.hugeTree]),
    );
  });

  test('issues are ranked worst first', () {
    context = const PerfContext(route: '/chat', scrolling: true);
    frame(0, buildMs: 18);
    frame(2000, rasterMs: 900);
    query('SELECT 1', 5000, ms: 150);
    final severities = detect().map((i) => i.severity.index).toList();
    expect(severities, [...severities]..sort());
    expect(severities.first, PerfSeverity.critical.index);
  });

  test('statements never carry user text into the report', () {
    expect(
      QueryLog.cleanSql(
        "SELECT *\n  FROM t WHERE body LIKE '%我的银行卡密码是一二三四五六%' "
        "AND type = 'image' AND id IN (?1, ?2, ?3)",
      ),
      "SELECT * FROM t WHERE body LIKE '…' AND type = 'image' AND id IN (?…)",
    );
  });
}