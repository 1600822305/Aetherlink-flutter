import 'dart:convert' show JsonEncoder;

import 'baseline.dart';
import 'diagnostics.dart';
import 'frame_collector.dart';
import 'memory_collector.dart';
import 'models/perf_context.dart';
import 'models/perf_models.dart';
import 'query_log.dart';
import 'stall_detector.dart';
import 'tree_scan.dart';

/// Everything collected in a session, ready to be written to files.
///
/// Holds measurements only: no message text, bound SQL values, URLs or keys.
class PerfReport {
  PerfReport({
    required this.createdAt,
    required this.device,
    required this.refreshRate,
    required this.issues,
    required FrameCollector frames,
    required Iterable<Stall> stalls,
    required QueryLog queries,
    required MemoryCollector memory,
    required this.tree,
    this.comparison,
    this.operations = const [],
    this.overhead = const {},
    this.evictedTraces = 0,
    this.discardedChanges = 0,
    this.pendingTraces = 0,
  }) : elapsedMs = frames.elapsedMs,
       fps = frames.liveFps().fps,
       slowFrames = frames.slowFrames,
       isolatedSlowFrames = frames.isolatedSlowFrames,
       slowRuns = frames.slowRuns,
       longestSlowRun = frames.longestSlowRun,
       estimatedMissed = frames.estimatedMissed,
       unmatchedFrames = frames.unmatchedFrames,
       omittedCaptures = frames.omittedCaptures,
       hasMixedBudgets = frames.hasMixedBudgets,
       firstBudgetMs = frames.firstBudgetMs,
       waitFrames = frames.waitFrames,
       evictedScenes = frames.evictedScenes,
       incidentCount = frames.incidentCount,
       frameCount = frames.frameCount,
       slowPct = frames.slowPct,
       budgetMs = frames.budgetMs,
       frames = frames.frames.toList(),
       incidents = [
         for (final incident in frames.incidents) incident.snapshot(),
       ],
       scenes = frames.scenes.map(SceneSummary.new).toList()
         ..sort((a, b) => b.frames.compareTo(a.frames)),
       stalls = [for (final s in stalls) s.toJson(frames.toSessionMs)],
       queries = [for (final query in queries.stats) query.snapshot()],
       memory = memory.toJson();

  final DateTime createdAt;

  /// Version, device model and so on, supplied by the host.
  final Map<String, Object?> device;
  final double refreshRate;
  final List<PerfIssue> issues;
  final int elapsedMs;
  final double fps;
  final int frameCount;
  final bool hasMixedBudgets;
  final double? firstBudgetMs;
  final int isolatedSlowFrames,
      slowRuns,
      longestSlowRun,
      estimatedMissed,
      unmatchedFrames,
      pendingTraces,
      omittedCaptures;
  final int slowFrames,
      waitFrames,
      evictedScenes,
      incidentCount,
      evictedTraces,
      discardedChanges;
  final List<Map<String, Object?>> operations;
  final Map<PerfWork, Map<String, int>> overhead;
  final PerfComparison? comparison;
  final double slowPct;
  final double budgetMs;
  final List<FrameSample> frames;
  final List<JankIncident> incidents;
  final List<SceneSummary> scenes;
  final List<Map<String, dynamic>> stalls;
  final List<QueryStat> queries;
  final Map<String, dynamic> memory;
  final TreeScan? tree;

  /// File name to contents.
  Map<String, String> toFiles() => {
    'report.md': toMarkdown(),
    'report.json': const JsonEncoder.withIndent('  ').convert(toJson()),
    'frames.csv': toFramesCsv(),
  };

  List<JankIncident> _worst(int count) =>
      ([...incidents]..sort((a, b) => b.worst.costMs.compareTo(a.worst.costMs)))
          .take(count)
          .toList()
        ..sort((a, b) => a.startMs.compareTo(b.startMs));

  List<QueryStat> _queriesBy(num Function(QueryStat q) of, int count) => ([
    ...queries,
  ]..sort((a, b) => of(b).compareTo(of(a)))).take(count).toList();

  Map<String, dynamic> toJson() => {
    'schemaVersion': 3,
    'createdAt': createdAt.toIso8601String(),
    'operations': operations,
    'actionLabels': {for (final a in PerfAction.values) a.name: a.label},
    'sidebarModeLabels': {
      for (final mode in PerfSidebarMode.values) mode.name: mode.label,
    },
    'markerLabels': {
      for (final marker in PerfMarker.values) marker.name: marker.label,
    },
    'monitorWork': {for (final e in overhead.entries) e.key.name: e.value},
    if (comparison != null) 'comparison': comparison!.toJson(),
    'device': device,
    'session': {
      'elapsedSec': elapsedMs ~/ 1000,
      'elapsedMs': elapsedMs,
      'refreshRate': round1(refreshRate),
      'budgetMs': round1(budgetMs),
      'frames': frameCount,
      'slowFrames': slowFrames,
      'isolatedSlowFrames': isolatedSlowFrames,
      'slowRuns': slowRuns,
      'longestSlowRun': longestSlowRun,
      'estimatedMissedFrames': estimatedMissed,
      'hasMixedBudgets': hasMixedBudgets,
      'firstBudgetMs': firstBudgetMs,
      'pendingTraces': pendingTraces,
      'unmatchedFrames': unmatchedFrames,
      'omittedCaptures': omittedCaptures,
      'waitFrames': waitFrames,
      'incidentCount': incidentCount,
      'evictedScenes': evictedScenes,
      'evictedTraces': evictedTraces,
      'discardedOperations': discardedChanges,
      'exportedFrames': frames.length,
      'exportedIncidents': incidents.length > 60 ? 60 : incidents.length,
      'firstFrameMs': frames.firstOrNull?.atMs,
      'lastFrameMs': frames.lastOrNull?.atMs,
      'slowFramePct': round1(slowPct * 100),
      'lastMotionFps': round1(fps),
    },
    'issues': [for (final i in issues) i.toJson()],
    'scenes': [for (final s in scenes) s.toJson()],
    'jankIncidents': [for (final i in _worst(60)) i.toJson()],
    'uiThreadStalls': stalls,
    'queries': {
      'slowest': [for (final q in _queriesBy((q) => q.maxMs, 30)) q.toJson()],
      'mostTime': [
        for (final q in _queriesBy((q) => q.totalMs, 20)) q.toJson(),
      ],
      'mostFrequent': [
        for (final q in _queriesBy((q) => q.count, 20)) q.toJson(),
      ],
    },
    'memory': memory,
    if (tree != null) 'tree': tree!.toJson(),
  };

  String toMarkdown() {
    final b = StringBuffer()
      ..writeln('# 性能报告')
      ..writeln()
      ..writeln('- 生成时间：${createdAt.toString().split('.').first}')
      ..writeln('- 采集时长：${_duration(elapsedMs)}')
      ..writeln(
        '- 共 $frameCount 帧，慢帧 $slowFrames（${round1(slowPct * 100)}%），'
        '绘制前等待超预算 $waitFrames 帧，两个计数可能重叠',
      )
      ..writeln(
        '- 零散慢帧 $isolatedSlowFrames 帧，连续慢帧 $slowRuns 段，最长 $longestSlowRun 帧。按耗时估算损失 $estimatedMissed 帧。',
      )
      ..writeln(
        '- 慢帧按 UI 或绘制耗时超预算判定。起始等待超过 4 ms 时整段计入 UI。绘制前等待单列，估算损失不等于屏幕实际丢帧。',
      )
      ..writeln('- 屏幕刷新率：${refreshRate.round()} Hz（每帧 ${round1(budgetMs)} 毫秒）');
    if (hasMixedBudgets) {
      b.writeln('- 本次采用过不同帧预算，逐帧预算见 CSV。刷新率稳定后请重新采集再比较基线。');
    }
    for (final e in device.entries) {
      b.writeln('- ${e.key}：${e.value}');
    }
    _writeComparison(b);
    b
      ..writeln()
      ..writeln('## 发现的问题（${issues.length}）')
      ..writeln();
    if (issues.isEmpty) {
      b.writeln(frameCount == 0 ? '还没有采集到数据。' : '这段时间没有发现明显问题。');
    }
    for (final (i, issue) in issues.indexed) {
      final last = issue.lastAtMs;
      b
        ..writeln('### ${i + 1}. [${issue.severity.label}] ${issue.title}')
        ..writeln()
        ..writeAll([for (final e in issue.evidence) '- $e\n'])
        ..writeAll([
          if (last != null)
            '- 最近一次：第 ${_duration(last)}，'
                '导出前 ${_duration(elapsedMs - last)}\n',
        ])
        ..writeln('- 往哪查：${issue.advice}')
        ..writeln();
    }

    b
      ..writeln()
      ..writeln('## 各场景表现')
      ..writeln()
      ..writeln('耗时单位为毫秒。等待指构建结束至绘制开始的间隔，连续出帧不足 100 毫秒时不显示帧率。')
      ..writeln()
      ..writeln(
        '| 场景 | 帧数 | 连续出帧 FPS | 慢帧 | 最长连续慢帧 | 构建 P95 | 等待 P95 | 绘制 P95 | 总耗时 P95 | 等待超预算 |',
      )
      ..writeln('|---|---|---|---|---|---|---|---|---|---|');
    for (final s in scenes) {
      b.writeln(
        '| ${s.scene.label} | ${s.frames} | '
        '${s.fps == 0 ? '—' : s.fps.round()} | '
        '${(s.slowPct * 100).toStringAsFixed(1)}% | '
        '${s.longestSlowRun} | ${round1(s.build.p95)} | ${round1(s.rasterWait.p95)} | '
        '${round1(s.raster.p95)} | ${round1(s.total.p95)} | ${s.waitFrames} |',
      );
    }

    b
      ..writeln()
      ..writeln('## 最严重的卡顿')
      ..writeln()
      ..writeln('同一场景内，下一慢帧距上次慢帧结束不超过 300 毫秒时合并为一组。组跨度包含中间的正常帧。')
      ..writeln()
      ..writeln(
        '| 峰值时刻 ms | 场景 | 总耗时 | 起始等待 / 构建 / 绘制前等待 / 绘制 | 组内慢帧 | 最长连续 | 估算损失 |',
      )
      ..writeln('|---|---|---|---|---|---|---|');
    for (final i in _worst(20)) {
      final w = i.worst;
      b.writeln(
        '| ${w.atMs} | ${w.scene.label} | '
        '${round1(w.totalMs)} | ${round1(w.delayMs)} / ${round1(w.buildMs)} / '
        '${round1(w.rasterWaitMs)} / ${round1(w.rasterMs)} | ${i.slowFrames} | '
        '${i.longestSlowRun} | ${i.droppedFrames} |',
      );
    }

    _writeDiagnostics(b);
    b
      ..writeln()
      ..writeln('## 最耗时的数据库查询')
      ..writeln()
      ..writeln('| 累计毫秒 | 次数 | 最久 | 最多行数 | 语句 |')
      ..writeln('|---|---|---|---|---|');
    for (final q in _queriesBy((q) => q.totalMs, 12)) {
      b.writeln(
        '| ${q.totalMs.round()} | ${q.count} | ${q.maxMs.round()} | '
        '${q.maxRows} | `${q.sql.replaceAll('|', '¦')}` |',
      );
    }

    b
      ..writeln()
      ..writeln('## 内存与界面规模')
      ..writeln()
      ..writeln('- 内存 ${memory['rssMb']} MB，峰值 ${memory['peakMb']} MB')
      ..writeln(
        '- 图片缓存 ${memory['imageCacheMb']} / ${memory['imageCacheMaxMb']} MB，'
        '${memory['imageCacheCount']} 张',
      );
    final tree = this.tree;
    if (tree != null) {
      b.writeln(
        '- 组件 ${tree.elements} 个，最多的：'
        '${tree.types.take(12).map((t) => '${t.type} ${t.count}').join('、')}',
      );
    }
    b
      ..writeln()
      ..writeln(
        '时间都是从开始采集算起。完整数据见 report.json，最近几千帧的逐帧数据见 '
        'frames.csv。报告里没有聊天内容、密钥和网址。',
      );
    return b.toString();
  }

  void _writeComparison(StringBuffer b) {
    final result = comparison;
    if (result == null) return;
    final baseline = result.baseline;
    b
      ..writeln()
      ..writeln('## 与基线对比')
      ..writeln()
      ..writeln(
        '基线 ${baseline.version} · ${baseline.createdAt.toIso8601String()} · ${round1(baseline.refreshRate)} Hz。'
        '差值按本次减基线计算。任一侧少于 60 帧时标为小样本。',
      );
    if (result.note != null) b.writeln(result.note);
    for (final row in result.rows) {
      b.writeln(
        '- ${row.scene}（${row.baselineFrames} → ${row.frames} 帧${row.isShort ? '，小样本' : ''}） ${row.summary}',
      );
    }
  }

  void _writeDiagnostics(StringBuffer b) {
    b
      ..writeln()
      ..writeln('## 组件、动画与离屏缓存')
      ..writeln()
      ..writeln('仅统计已接入的组件。构建含首次挂载，布局和绘制记录缓存边界的调用。制图同步耗时不包含后续 GPU 工作。')
      ..writeln('同帧和相邻下一帧的慢帧比例用于排查时间关联，不能证明因果。')
      ..writeln()
      ..writeln(
        '| 场景 | 标记 | 次数 | 同帧慢帧 | 同帧等待超时 | 下一帧慢帧 | 最短帧间隔 ms | 最短制图间隔 μs | 同步峰值 μs | 最大像素数 |',
      )
      ..writeln('|---|---|---|---|---|---|---|---|---|---|');
    for (final scene in scenes) {
      for (final e in scene.markers.entries) {
        final m = e.value;
        b.writeln(
          '| ${scene.scene.label} | ${e.key.label} | ${m.count} | ${m.slowFrames}/${m.frames} | '
          '${m.waitFrames}/${m.frames} | ${m.nextFrameSamples == 0 ? '—' : '${m.nextSlowFrames}/${m.nextFrameSamples}'} | '
          '${m.minIntervalMs ?? '—'} | ${m.minCaptureIntervalUs ?? '—'} | '
          '${m.captureSamples > 0 ? m.maxSyncUs : '—'} | ${m.captureSamples > 0 ? m.maxPixels : '—'} |',
        );
      }
    }
    b
      ..writeln()
      ..writeln('## 监控自身开销')
      ..writeln()
      ..writeln('统计部分同步代码，嵌套记录有重叠，不宜直接相加。不含子组件构建、GPU、系统分享与后台压缩。')
      ..writeln()
      ..writeln('| 项目 | 次数 | 累计 μs | 单次峰值 μs |')
      ..writeln('|---|---|---|---|');
    for (final e in overhead.entries) {
      b.writeln(
        '| ${e.key.label} | ${e.value['count']} | ${e.value['totalUs']} | ${e.value['maxUs']} |',
      );
    }
    b
      ..writeln()
      ..writeln(
        '逐帧保留最近 ${frames.length}/$frameCount 帧。操作时间线保留 ${operations.length} 条，'
        '已淘汰 $discardedChanges 条操作、$evictedTraces 帧未匹配标记和 $evictedScenes 个场景。',
      )
      ..writeln(
        '未匹配到帧标记 $unmatchedFrames 帧，尚未收到耗时的帧记录 $pendingTraces 条，省略超出单帧上限的制图明细 $omittedCaptures 条。',
      )
      ..writeln(
        '“触摸拖动”表示未识别目标的触摸，可能含点击及松手后 500 毫秒。'
        '最近的帧可能尚未由引擎上报。',
      );
  }

  String toFramesCsv() {
    final b = StringBuffer(
      'at_ms,delay_ms,build_ms,raster_ms,total_ms,scene,messages,raster_wait_ms,frame_number,budget_ms,slow,wait_over_budget,action,sidebar_mode,markers,captures_us,at_us,cost_ms,estimated_missed,previous_wait_ms,previous_captures,trace_matched,omitted_captures\n',
    );
    for (final f in frames) {
      b.writeln(
        '${f.atMs},${f.delayMs.toStringAsFixed(3)},${f.buildMs.toStringAsFixed(3)},'
        '${f.rasterMs.toStringAsFixed(3)},${f.totalMs.toStringAsFixed(3)},'
        '"${f.scene.label.replaceAll('"', '""')}",${f.messages ?? ''},'
        '${f.rasterWaitMs.toStringAsFixed(3)},${f.frameNumber},${f.budgetMs.toStringAsFixed(3)},'
        '${f.isSlow ? 1 : 0},${f.hasLongWait ? 1 : 0},${f.scene.operation?.action.name ?? ''},'
        '${f.scene.operation?.mode?.name ?? ''},${f.trace?.summary ?? ''},${f.trace?.captureSummary ?? ''},'
        '${f.atUs},${f.costMs.toStringAsFixed(3)},${f.estimatedMissed},'
        '${f.previousWaitMs?.toStringAsFixed(3) ?? ''},${f.previousCaptures.map((m) => m.name).join('|')},'
        '${f.trace == null ? 0 : 1},${f.trace?.omittedCaptures ?? 0}',
      );
    }
    return b.toString();
  }

  static String _duration(int ms) {
    final s = ms ~/ 1000;
    return s < 60 ? '$s 秒' : '${s ~/ 60} 分 ${s % 60} 秒';
  }
}
