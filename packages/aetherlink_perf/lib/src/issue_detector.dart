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
      ..._rasterWait(frames),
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
  static bool _noticeable(JankIncident i) =>
      i.maxCostPeriods >= 2 ||
      i.slowFrames >= 3 ||
      i.maxTotalMs >= FrameCollector.frozenMs;

  Iterable<PerfIssue> _jank(FrameCollector frames, QueryLog queries) sync* {
    final groups = <(PerfScene, FrameBound), List<JankIncident>>{};
    for (final i in frames.incidents) {
      if (!_noticeable(i)) continue;
      (groups[(i.worst.scene, i.worst.bound)] ??= []).add(i);
    }
    for (final MapEntry(key: (scene, bound), value: list) in groups.entries) {
      list.sort((a, b) => b.worst.costMs.compareTo(a.worst.costMs));
      final worst = list.first.worst;
      final ms = worst.costMs;
      final dropped = list.fold(0, (sum, i) => sum + i.droppedFrames);
      final frozen = list.any((i) => i.maxTotalMs >= FrameCollector.frozenMs);
      final run = list.map((i) => i.longestSlowRun).reduce(math.max);
      final stutterMs = list.map((i) => i.longestRunMissedMs).reduce(math.max);
      final slow = list.fold(0, (n, i) => n + i.slowFrames);
      final stats = frames.scenes.where((s) => s.scene == scene).firstOrNull;
      final captures = {
        ...worst.previousCaptures,
        ...?worst.trace?.counts.keys.where((m) => m.isCapture),
      };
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
          '达到提示门槛的 ${list.length} 组共 $slow 个慢帧，最长连续 $run 帧，按耗时估算损失 $dropped 帧',
          '第 ${worst.atMs} 毫秒的帧总耗时 ${_ms(worst.totalMs)}'
              '（起始等待 ${_ms(worst.delayMs)}、构建 ${_ms(worst.buildMs)}、'
              '绘制前等待 ${_ms(worst.rasterWaitMs)}、绘制 ${_ms(worst.rasterMs)}），'
              '单阶段预算 ${_ms(worst.budgetMs)}',
          if (stats != null && stats.slowAfterWait > 0)
            '场景内有相邻前帧的慢帧中，${stats.slowAfterWait}/${stats.previousWaitSamples} 的前帧绘制前等待超预算',
          if (captures.isNotEmpty)
            '峰值帧或相邻前一帧记录到${captures.map((m) => m.label).join('、')}，仅说明时间接近',
          if (stats != null) ..._captureEvidence(stats),
          if (worst.messages != null) '当时列表里有 ${worst.messages} 条',
          ..._queriesNear(frames, queries, list.take(5)),
        ],
        advice: switch (bound) {
          FrameBound.build =>
            '界面线程构建或排版太重：查这一刻重建了多少组件、长列表是不是一次排版太多行、'
                '构建过程里有没有同步的解析或计算。',
          FrameBound.raster when captures.isNotEmpty =>
            '对照主页面与侧栏的制图标记、绘制前等待和后续帧，检查缓存刷新是否与峰值反复同时出现。',
          FrameBound.raster => '绘制太重：查大面积的阴影、模糊、半透明叠加、裁剪，逐帧缩放的文字，以及过大的图片。',
          FrameBound.blocked =>
            '轮到出帧时界面线程还在忙别的事：查这一刻的 JSON 解析、数据库结果转换、'
                '文件读写或大段循环，挪到后台线程。',
        },
      );
    }
  }

  Iterable<String> _captureEvidence(SceneStats stats) sync* {
    for (final e in stats.markers.entries) {
      if (!e.key.isCapture || e.value.frames < 2) continue;
      final m = e.value;
      yield '场景内${e.key.label} ${m.count} 次，所在帧超预算 ${m.slowFrames}/${m.frames}，'
          '${m.nextFrameSamples == 0 ? '暂无相邻下一帧样本' : '相邻下一帧超预算 ${m.nextSlowFrames}/${m.nextFrameSamples}'}';
    }
  }

  Iterable<PerfIssue> _rasterWait(FrameCollector frames) sync* {
    for (final s in frames.scenes) {
      if (s.waitFrames == 0) continue;
      final peak = s.rasterWait.max;
      if (s.maxWaitPeriods < 2 && s.waitFrames < 3) continue;
      yield PerfIssue(
        kind: PerfIssueKind.rasterWait,
        subject: s.scene.label,
        severity: peak >= FrameCollector.frozenMs
            ? PerfSeverity.critical
            : peak >= 100
            ? PerfSeverity.high
            : peak >= 50 || s.waitFrames >= 10
            ? PerfSeverity.medium
            : PerfSeverity.low,
        title: '${s.scene.label} 绘制前等待过长',
        count: s.waitFrames,
        evidence: [
          '构建结束到绘制开始最长等待 ${_ms(peak)}，${s.waitFrames} 帧等待超过预算，其中 ${s.waitOnlyFrames} 帧未被判为慢帧。',
          ..._captureEvidence(s),
        ],
        advice: '检查前后帧的绘制压力、缓存制图与渲染队列。等待可能与前一帧绘制重叠，不直接折算掉帧。',
      );
    }
  }

  /// 只报告时间关系，异步数据库操作未必阻塞 UI。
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
      yield '附近完成的数据库操作（耗时含排队）${_ms((q.endUs - q.startUs) / 1000)}、'
          '${q.rows} 行，${q.sql}';
    }
  }

  Iterable<PerfIssue> _stalls(
    FrameCollector frames,
    Iterable<Stall> stalls,
    QueryLog queries,
  ) sync* {
    if (stalls.isEmpty) return;
    final groups = <String, List<Stall>>{};
    // 只按实际占用 UI 的时间去重，不能用包含正常帧和绘制等待的整组跨度。
    final blocked = frames.frames
        .where((f) => f.delayMs + f.buildMs >= 100)
        .toList();
    for (final s in stalls) {
      final from = frames.toSessionMs(s.startUs);
      final to = frames.toSessionMs(s.endUs);
      final explained =
          blocked.any(
            (f) => f.atMs <= to && f.atMs + f.delayMs + f.buildMs >= from,
          ) ||
          frames.incidents.any((i) {
            final f = i.worst;
            final uiMs = f.delayMs + f.buildMs;
            return uiMs >= 100 && f.atMs <= to && f.atMs + uiMs >= from;
          });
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
        evidence: ['共 ${list.length} 次，最久 ${_ms(worst)}；心跳回调延迟，可能影响触摸响应'],
        advice:
            '检查主线程的同步工作，例如大 JSON 解析、文件读写、'
            '加解密、大段字符串或列表处理，挪到后台线程。',
      );
    }
  }

  Iterable<PerfIssue> _lowFrameRate(FrameCollector frames) sync* {
    if (frames.hasMixedBudgets) return;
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
              '慢帧占 ${(s.slowPct * 100).toStringAsFixed(1)}%（构建 p95 ${_ms(s.build.p95)}、绘制 p95 ${_ms(s.raster.p95)}）',
        ],
        advice:
            '检查绘制前等待和系统刷新率限制（省电模式、应用刷新率设置），'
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
        advice: '耗时包含排队，检查是否同时发起过多查询，以及能否合并同类请求。',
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
