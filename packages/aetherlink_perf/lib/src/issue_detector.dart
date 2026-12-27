import 'dart:math' as math;

import 'frame_collector.dart';
import 'memory_collector.dart';
import 'models/perf_context.dart';
import 'models/perf_models.dart';
import 'query_log.dart';
import 'stall_detector.dart';
import 'tree_scan.dart';

/// Turns raw measurements into a ranked list of problems, each with the numbers
/// behind it and where to look first.
class IssueDetector {
  const IssueDetector();

  List<PerfIssue> detect({
    required FrameCollector frames,
    required Iterable<Stall> stalls,
    required QueryLog queries,
    required MemoryCollector memory,
    TreeScan? tree,
  }) {
    final issues = [
      ..._jank(frames, queries),
      ..._stalls(frames, stalls, queries),
      ..._lowFrameRate(frames),
      ..._queries(frames, queries),
      ..._idleRendering(frames),
      ..._memory(memory),
      if (tree != null) ..._tree(tree),
    ];
    issues.sort((a, b) {
      final bySeverity = a.severity.index.compareTo(b.severity.index);
      return bySeverity != 0 ? bySeverity : b.count.compareTo(a.count);
    });
    return issues;
  }

  /// One or two slightly late frames are not something anyone can see.
  static bool _noticeable(JankIncident i, double budgetMs) =>
      i.worst.costMs >= budgetMs * 2 || i.slowFrames >= 3;

  Iterable<PerfIssue> _jank(FrameCollector frames, QueryLog queries) sync* {
    final groups = <(PerfScene, FrameBound), List<JankIncident>>{};
    for (final i in frames.incidents) {
      if (!_noticeable(i, frames.budgetMs)) continue;
      (groups[(i.worst.scene, i.worst.bound)] ??= []).add(i);
    }
    for (final MapEntry(key: (scene, bound), value: list) in groups.entries) {
      list.sort((a, b) => b.worst.costMs.compareTo(a.worst.costMs));
      final worst = list.first.worst;
      final ms = worst.costMs;
      final dropped = list.fold(0, (sum, i) => sum + i.droppedFrames);
      final frozen = worst.totalMs >= FrameCollector.frozenMs;
      // Many mildly late frames in a row are felt just like one long one.
      final stutterMs =
          list.map((i) => i.droppedFrames).reduce(math.max) * frames.budgetMs;
      yield PerfIssue(
        kind: PerfIssueKind.jank,
        severity: frozen
            ? PerfSeverity.critical
            : ms >= 100 ||
                  stutterMs >= 150 ||
                  (ms >= 50 && list.length >= 5)
            ? PerfSeverity.high
            : ms >= 50 || stutterMs >= 60 || list.length >= 10
            ? PerfSeverity.medium
            : PerfSeverity.low,
        subject: '${scene.label}|${bound.name}',
        title: '${scene.label} 时${frozen ? '卡死' : '卡顿'}（${bound.label}）',
        count: list.length,
        lastAtMs: list.map((i) => i.endMs).reduce(math.max),
        evidence: [
          '共 ${list.length} 次，掉了约 $dropped 帧；最久一帧 ${_ms(ms)}'
              '（等待 ${_ms(worst.delayMs)}、构建 ${_ms(worst.buildMs)}、'
              '绘制 ${_ms(worst.rasterMs)}），每帧应在 ${_ms(frames.budgetMs)} 内',
          if (worst.messages != null) '当时列表里有 ${worst.messages} 条',
          ..._queriesNear(frames, queries, list.take(5)),
        ],
        advice: switch (bound) {
          FrameBound.build =>
            '界面线程构建或排版太重：查这一刻重建了多少组件、长列表是不是一次排版太多行、'
                '构建过程里有没有同步的解析或计算。',
          FrameBound.raster => '绘制太重：查大面积的阴影、模糊、半透明叠加、裁剪，逐帧缩放的文字，以及过大的图片。',
          FrameBound.blocked =>
            '轮到出帧时界面线程还在忙别的事：查这一刻的 JSON 解析、数据库结果转换、'
                '文件读写或大段循环，挪到后台线程。',
        },
      );
    }
  }

  /// Slow queries that finished just before or during the jank: the likely
  /// source of the work that made the frame late.
  Iterable<String> _queriesNear(
    FrameCollector frames,
    QueryLog queries,
    Iterable<JankIncident> incidents,
  ) sync* {
    final near = <String, QueryEvent>{};
    for (final i in incidents) {
      for (final q in queries.events) {
        final end = frames.toSessionMs(q.endUs);
        if (end < i.startMs - 200 || end > i.endMs) continue;
        final known = near[q.sql];
        if (known == null || q.rows > known.rows) near[q.sql] = q;
      }
    }
    final top = near.values.toList()
      ..sort((a, b) => (b.endUs - b.startUs).compareTo(a.endUs - a.startUs));
    for (final q in top.take(3)) {
      yield '卡顿前刚读完数据库：${_ms((q.endUs - q.startUs) / 1000)}、'
          '${q.rows} 行，${q.sql}';
    }
  }

  Iterable<PerfIssue> _stalls(
    FrameCollector frames,
    Iterable<Stall> stalls,
    QueryLog queries,
  ) sync* {
    final groups = <String, List<Stall>>{};
    for (final s in stalls) {
      // A slow frame blocks the thread too; that one is already reported.
      final from = frames.toSessionMs(s.startUs) - 150;
      final to = frames.toSessionMs(s.endUs) + 50;
      final explained = frames.incidents.any(
        (i) => i.startMs <= to && i.endMs >= from,
      );
      if (!explained) (groups[s.scene] ??= []).add(s);
    }
    for (final MapEntry(key: scene, value: list) in groups.entries) {
      final worst = list.map((s) => s.durationMs).reduce(math.max);
      yield PerfIssue(
        kind: PerfIssueKind.stall,
        severity: worst >= 700
            ? PerfSeverity.critical
            : worst >= 300
            ? PerfSeverity.high
            : worst >= 150 || list.length >= 5
            ? PerfSeverity.medium
            : PerfSeverity.low,
        subject: scene,
        title: '$scene 时界面线程卡住',
        count: list.length,
        lastAtMs: list.map((s) => frames.toSessionMs(s.endUs)).reduce(math.max),
        evidence: ['共 ${list.length} 次，最久 ${_ms(worst)}；期间没有出帧，点击和滑动都不会有反应'],
        advice:
            '不是画面太重，而是主线程在做别的同步工作：查大 JSON 解析、文件读写、'
            '加解密、大段字符串或列表处理，挪到后台线程。',
      );
    }
  }

  Iterable<PerfIssue> _lowFrameRate(FrameCollector frames) sync* {
    final target = 1000 / frames.budgetMs;
    for (final s in frames.scenes) {
      if (!s.scene.isMotion || s.motionUs < 1000000) continue;
      // Slow frames explain the rate by themselves and are reported as jank.
      if (s.fps >= target * 0.8 || s.slowPct >= 0.1) continue;
      yield PerfIssue(
        kind: PerfIssueKind.lowFrameRate,
        severity: s.fps < target * 0.55
            ? PerfSeverity.medium
            : PerfSeverity.low,
        subject: s.scene.label,
        title: '${s.scene.label} 时帧率偏低',
        count: 1,
        evidence: [
          '平均 ${s.fps.round()} 帧，屏幕能到 ${target.round()} 帧；'
              '但每帧都没超时（构建 p95 ${_ms(s.build.p95)}、绘制 p95 ${_ms(s.raster.p95)}）',
        ],
        advice:
            '应用本身来得及，多半是系统限制了刷新率（省电模式、厂商的应用刷新率设置），'
            '或动画没有每帧都更新。',
      );
    }
  }

  Iterable<PerfIssue> _queries(FrameCollector frames, QueryLog queries) sync* {
    final queued = queries.stats.where((q) => q.queuedCount > 0).toList()
      ..sort((a, b) => b.queuedCount.compareTo(a.queuedCount));
    if (queued.isNotEmpty) {
      final worst = queued.map((q) => q.queuedMaxMs).reduce(math.max);
      yield PerfIssue(
        kind: PerfIssueKind.queryQueue,
        severity: worst >= 500
            ? PerfSeverity.high
            : worst >= 200
            ? PerfSeverity.medium
            : PerfSeverity.low,
        subject: 'queue',
        title: '数据库查询挤在一起排队（最久等 ${_ms(worst)}）',
        count: queued.fold(0, (sum, q) => sum + q.queuedCount),
        lastAtMs: queued
            .map((q) => frames.toSessionMs(q.lastAtUs))
            .reduce(math.max),
        evidence: [
          '最多同时有 ${queries.longestQueue} 条在等，涉及 ${queued.length} 种语句',
          for (final q in queued.take(3)) '${q.queuedCount} 次：${q.sql}',
        ],
        advice: '不是单条慢，是一次发得太多。同类的合并成一次查，不急的往后放。',
      );
    }
    for (final q in queries.stats) {
      if (q.slowCount > 0) {
        yield PerfIssue(
          kind: PerfIssueKind.slowQuery,
          severity: q.slowMaxMs >= 1000
              ? PerfSeverity.high
              : q.slowMaxMs >= 300 || q.slowCount >= 10
              ? PerfSeverity.medium
              : PerfSeverity.low,
          subject: q.sql,
          title: '数据库查询慢（最久 ${_ms(q.slowMaxMs)}）',
          count: q.slowCount,
          lastAtMs: frames.toSessionMs(q.lastAtUs),
          evidence: [
            q.sql,
            '执行 ${q.count} 次，其中 ${q.slowCount} 次超过 ${QueryLog.slowMs.round()} 毫秒；'
                '最多返回 ${q.maxRows} 行；最慢那次在「${q.slowScene}」',
          ],
          advice: q.maxRows >= 500
              ? '一次取的行太多：分页，或只取要用的列。'
              : '查有没有合适的索引、是不是整条读出了很大的字段。',
        );
      }
      if (q.burst >= 50) {
        yield PerfIssue(
          kind: PerfIssueKind.queryBurst,
          severity: q.burst >= 200 ? PerfSeverity.high : PerfSeverity.medium,
          subject: q.sql,
          title: '同一条查询 1 秒内执行 ${q.burst} 次',
          count: q.burst,
          lastAtMs: frames.toSessionMs(q.lastAtUs),
          evidence: [q.sql, '发生在「${q.burstScene}」，累计执行 ${q.count} 次'],
          advice: '像是在循环里逐条查询，改成一次批量查。',
        );
      }
    }
  }

  Iterable<PerfIssue> _idleRendering(FrameCollector frames) sync* {
    final groups = <PerfScene, List<IdleRun>>{};
    for (final r in frames.idleRuns) {
      (groups[r.scene] ??= []).add(r);
    }
    for (final MapEntry(key: scene, value: runs) in groups.entries) {
      final longest = runs.reduce(
        (a, b) => a.durationMs >= b.durationMs ? a : b,
      );
      yield PerfIssue(
        kind: PerfIssueKind.idleRendering,
        severity: longest.durationMs >= 30000
            ? PerfSeverity.medium
            : PerfSeverity.low,
        subject: scene.label,
        title: '${scene.route ?? '未知页面'} 没有操作时仍在不停重画',
        count: runs.length,
        lastAtMs: runs.last.endMs,
        evidence: [
          '最长连续 ${longest.durationMs ~/ 1000} 秒，每秒约 '
              '${(longest.frames * 1000 / longest.durationMs).round()} 帧',
        ],
        advice: '会耗电发热。查一直在转的加载圈、呼吸或闪烁动画，以及看不见却没停的动画。',
      );
    }
  }

  Iterable<PerfIssue> _memory(MemoryCollector memory) sync* {
    final rise = memory.floorRise;
    if (rise != null) {
      final grew = rise.toMb - rise.fromMb;
      if (grew >= 100 && rise.toMb >= rise.fromMb * 1.3) {
        yield PerfIssue(
          kind: PerfIssueKind.memoryGrowth,
          severity: grew >= 300 ? PerfSeverity.high : PerfSeverity.medium,
          subject: 'rss',
          title: '内存只涨不降（+${grew.round()} MB）',
          evidence: [
            '最低占用从 ${rise.fromMb.round()} MB 涨到 ${rise.toMb.round()} MB，'
                '峰值 ${memory.peakMb.round()} MB',
            '其中图片缓存 ${memory.imageMb.round()} MB（${memory.imageCount} 张）',
          ],
          advice:
              '反复进出同一个页面看是否每次都涨：是的话查没释放的控制器、监听和缓存；'
              '也可能只是打开过大量内容。',
        );
      }
    }
    if (memory.imageMaxMb > 0 && memory.imageMb >= memory.imageMaxMb * 0.9) {
      yield PerfIssue(
        kind: PerfIssueKind.imageCachePressure,
        severity: PerfSeverity.low,
        subject: 'imageCache',
        title: '图片缓存快满了',
        evidence: [
          '${memory.imageMb.round()} / ${memory.imageMaxMb.round()} MB，'
              '${memory.imageCount} 张',
        ],
        advice: '来回滑动时图片会反复解码。按显示大小解码图片，不要按原图。',
      );
    }
  }

  Iterable<PerfIssue> _tree(TreeScan tree) sync* {
    if (tree.oversizedImages.isNotEmpty) {
      final total = tree.oversizedImages.fold(0.0, (sum, i) => sum + i.mb);
      yield PerfIssue(
        kind: PerfIssueKind.oversizedImage,
        severity: total >= 100 ? PerfSeverity.medium : PerfSeverity.low,
        subject: 'images',
        title: '图片解码得比显示的大很多',
        count: tree.oversizedImages.length,
        evidence: [
          for (final i in tree.oversizedImages.take(5))
            '原图 ${i.width}×${i.height}，只显示 ${i.shownWidth}×${i.shownHeight}，'
                '占 ${i.mb.round()} MB',
        ],
        advice: '给图片加 cacheWidth 或 ResizeImage，按显示大小解码。',
      );
    }
    if (tree.elements >= 10000) {
      yield PerfIssue(
        kind: PerfIssueKind.hugeTree,
        severity: tree.elements >= 30000
            ? PerfSeverity.medium
            : PerfSeverity.low,
        subject: 'tree',
        title: '界面上同时挂着 ${tree.elements} 个组件',
        evidence: [
          '最多的：${tree.types.take(8).map((t) => '${t.type} ${t.count}').join('、')}',
        ],
        advice: '滚出屏幕的列表项可能没有回收，或下层页面仍保持着大量内容。',
      );
    }
  }

  static String _ms(double ms) =>
      '${ms >= 10 ? ms.round() : ms.toStringAsFixed(1)} 毫秒';
}
