import 'dart:convert' show JsonEncoder;

import 'frame_collector.dart';
import 'memory_collector.dart';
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
  }) : elapsedMs = frames.elapsedMs,
       fps = frames.liveFps().fps,
       frameCount = frames.frameCount,
       slowPct = frames.slowPct,
       budgetMs = frames.budgetMs,
       frames = frames.frames.toList(),
       incidents = frames.incidents.toList(),
       scenes = frames.scenes.toList()
         ..sort((a, b) => b.frames.compareTo(a.frames)),
       stalls = [for (final s in stalls) s.toJson(frames.toSessionMs)],
       queries = queries.stats.toList(),
       memory = memory.toJson();

  final DateTime createdAt;

  /// Version, device model and so on, supplied by the host.
  final Map<String, Object?> device;
  final double refreshRate;
  final List<PerfIssue> issues;
  final int elapsedMs;
  final double fps;
  final int frameCount;
  final double slowPct;
  final double budgetMs;
  final List<FrameSample> frames;
  final List<JankIncident> incidents;
  final List<SceneStats> scenes;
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
    'createdAt': createdAt.toIso8601String(),
    'device': device,
    'session': {
      'elapsedSec': elapsedMs ~/ 1000,
      'refreshRate': round1(refreshRate),
      'budgetMs': round1(budgetMs),
      'frames': frameCount,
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
      ..writeln('- 屏幕刷新率：${refreshRate.round()} Hz（每帧 ${round1(budgetMs)} 毫秒）');
    for (final e in device.entries) {
      b.writeln('- ${e.key}：${e.value}');
    }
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
      ..writeln('| 场景 | 帧数 | 连续出帧时的帧率 | 慢帧 | 构建 p95 | 绘制 p95 |')
      ..writeln('|---|---|---|---|---|---|');
    for (final s in scenes.take(20)) {
      b.writeln(
        '| ${s.scene.label} | ${s.frames} | '
        '${s.fps == 0 ? '—' : s.fps.round()} | '
        '${(s.slowPct * 100).toStringAsFixed(1)}% | '
        '${round1(s.build.p95)} | ${round1(s.raster.p95)} |',
      );
    }

    b
      ..writeln()
      ..writeln('## 最严重的卡顿')
      ..writeln()
      ..writeln('| 时间 | 场景 | 最久一帧 | 等待 / 构建 / 绘制 | 掉帧 |')
      ..writeln('|---|---|---|---|---|');
    for (final i in _worst(20)) {
      final w = i.worst;
      b.writeln(
        '| ${_duration(i.startMs)} | ${w.scene.label} | '
        '${round1(w.costMs)} | ${round1(w.delayMs)} / ${round1(w.buildMs)} / '
        '${round1(w.rasterMs)} | ${i.droppedFrames} |',
      );
    }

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

  String toFramesCsv() {
    final b = StringBuffer(
      'at_ms,delay_ms,build_ms,raster_ms,total_ms,scene,messages\n',
    );
    for (final f in frames) {
      b.writeln(
        '${f.atMs},${round1(f.delayMs)},${round1(f.buildMs)},'
        '${round1(f.rasterMs)},${round1(f.totalMs)},'
        '"${f.scene.label}",${f.messages ?? ''}',
      );
    }
    return b.toString();
  }

  static String _duration(int ms) {
    final s = ms ~/ 1000;
    return s < 60 ? '$s 秒' : '${s ~/ 60} 分 ${s % 60} 秒';
  }
}
