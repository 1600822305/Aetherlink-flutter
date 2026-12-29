/// 时间线分块：把事件流切成「单条事件 / 折叠工作段」两种块，
/// 纯函数，UI 与折叠规则解耦（改折叠策略只动这里）。
library;

import 'dart:convert';

import 'package:aetherlink_flutter/features/agent/application/engine/agent_engine.dart'
    show kToolAttemptCompletion;
import 'package:aetherlink_flutter/features/agent/application/management_tool_view.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_event.dart';

/// attempt_completion 卡片：单独成块，不折进工作段。
bool isCompletionCard(AgentEvent e) =>
    e is ToolCallEvent && e.toolName == kToolAttemptCompletion;

sealed class TimelineBlock {
  const TimelineBlock();
}

class SingleBlock extends TimelineBlock {
  const SingleBlock(this.event);

  final AgentEvent event;
}

class SegmentBlock extends TimelineBlock {
  SegmentBlock(this.events);

  final List<AgentEvent> events;

  Iterable<ToolCallEvent> get toolCalls => events.whereType<ToolCallEvent>();

  /// 段内容不可变（块实例随前缀复用），摘要与行统计惰性算一次。
  String? _summary;
  ({int added, int removed})? _stats;
}

/// 段头动词摘要：按段内占主导的工具类别给一句「在做什么」。
String segmentSummary(SegmentBlock block) =>
    block._summary ??= _segmentSummary(block);

String _segmentSummary(SegmentBlock block) {
  var read = 0, write = 0, exec = 0, other = 0, previews = 0;
  final management = <ManagementTool>{};
  var managed = 0;
  for (final e in block.toolCalls) {
    if (ManagementTool.of(e.toolName) case final tool?) {
      management.add(tool);
      managed++;
      continue;
    }
    final name = e.toolName.toLowerCase();
    if (name.contains('terminal') || name.contains('execute')) {
      exec++;
    } else if (name == 'apply_patch' && _isPatchPreview(e.argsDetail)) {
      previews++;
    } else if (name == 'apply_patch' ||
        name.contains('write') ||
        name.contains('create') ||
        name.contains('edit') ||
        name.contains('diff') ||
        name.contains('replace') ||
        name.contains('insert') ||
        name.contains('delete') ||
        name.contains('rename') ||
        name.contains('move') ||
        name.contains('copy')) {
      write++;
    } else if (name.contains('read') ||
        name.contains('list') ||
        name.contains('search') ||
        name.contains('get') ||
        name.contains('fetch')) {
      read++;
    } else {
      other++;
    }
  }
  final max = [read, write, exec, other].reduce((a, b) => a > b ? a : b);
  if (managed > 0 && managed >= max && managed >= previews) {
    return management.length == 1 ? management.first.label : 'MCP 与技能管理';
  }
  if (max == 0) return previews > 0 ? '预演补丁' : '思考';
  if (max == exec) return '执行命令';
  if (max == write) return '修改文件';
  if (max == read) return '检索查看';
  return '调用工具';
}

bool _isPatchPreview(String? args) {
  if (args == null) return false;
  try {
    final data = jsonDecode(args);
    return data is Map && data['dry_run'] == true;
  } on FormatException {
    return false;
  }
}

/// 单条工具的行统计缓存（按事件 id）：成功后参数不再变，避免每次
/// 重建都对全量 argsJson 重复 jsonDecode。
final Map<String, ({int added, int removed})> _lineStatsCache = {};

({int added, int removed}) _eventLineStats(String raw) {
  var added = 0, removed = 0;
  int lines(String s) => s.isEmpty ? 0 : '\n'.allMatches(s).length + 1;

  void countArgs(Map<String, dynamic> args) {
    final content = args['content'];
    if (content is String) added += lines(content);
    final search = args['search'];
    if (search is String) removed += lines(search);
    final replace = args['replace'];
    if (replace is String) added += lines(replace);
    final diff = args['diff'];
    if (diff is String) {
      for (final line in const LineSplitter().convert(diff)) {
        if (line.startsWith('+') && !line.startsWith('+++')) added++;
        if (line.startsWith('-') && !line.startsWith('---')) removed++;
      }
    }
    final edits = args['edits'];
    if (edits is List) {
      for (final e in edits) {
        if (e is Map<String, dynamic>) countArgs(e);
      }
    }
  }

  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) countArgs(decoded);
  } on FormatException {
    // 非 JSON 参数不参与统计。
  }
  return (added: added, removed: removed);
}

/// 单条工具调用的增删行数（工具行右侧 +N −N）；仅成功的调用。
({int added, int removed}) toolLineStats(ToolCallEvent e) {
  // skill_manage 的 content 是技能正文，不能计入工作区代码变更。
  if (ManagementTool.of(e.toolName) != null) return (added: 0, removed: 0);
  final raw = e.argsDetail;
  if (e.state != AgentToolCallState.success || raw == null || raw.isEmpty) {
    return (added: 0, removed: 0);
  }
  return _lineStatsCache[e.id] ??= e.toolName == 'apply_patch'
      ? _patchLineStats(e.resultDetail)
      : _eventLineStats(raw);
}

({int added, int removed}) _patchLineStats(String? result) {
  if (result != null) {
    try {
      final payload = jsonDecode(result);
      final data = payload is Map ? payload['data'] : null;
      if (data is Map &&
          data['dryRun'] == false &&
          data['linesAdded'] is int &&
          data['linesRemoved'] is int) {
        return (
          added: data['linesAdded'] as int,
          removed: data['linesRemoved'] as int,
        );
      }
    } on FormatException {
      // Hook 改写输出后不再从输入估算，避免把预演当成写入。
    }
  }
  return (added: 0, removed: 0);
}

/// 段内代码行变更统计（Devin 风格段头 +N −N）：从写类工具的
/// 完整参数里估算——content/replace 行数计增、search 行数计减，
/// diff 文本按 +/− 前缀行计。仅统计成功的调用。
({int added, int removed}) segmentLineStats(SegmentBlock block) =>
    block._stats ??= _segmentLineStats(block);

({int added, int removed}) _segmentLineStats(SegmentBlock block) {
  if (_lineStatsCache.length > 4096) {
    // 只淘汰最早插入的一半，避免整体清空后雪崩式重新解码。
    final drop = _lineStatsCache.keys.take(2048).toList();
    drop.forEach(_lineStatsCache.remove);
  }
  var added = 0, removed = 0;
  for (final e in block.toolCalls) {
    if (e.state != AgentToolCallState.success) continue;
    final raw = e.argsDetail;
    if (raw == null || raw.isEmpty) continue;
    final stats = toolLineStats(e);
    added += stats.added;
    removed += stats.removed;
  }
  return (added: added, removed: removed);
}

/// 最新计划快照（顶部计划纪要条数据源）；空快照表示计划已
/// 收尾清空，返 null 隐藏面板。
PlanUpdateEvent? latestPlan(List<AgentEvent> events) {
  PlanUpdateEvent? plan;
  for (final e in events) {
    if (e is PlanUpdateEvent) plan = e;
  }
  if (plan == null || plan.items.isEmpty) return null;
  return plan;
}

/// 单次管理操作直接展示结果，多次操作仍遵守用户的自动折叠设置。
void appendTimelineSegment(
  List<TimelineBlock> blocks,
  List<AgentEvent> run,
  int runTools, {
  required bool collapse,
  required bool closed,
}) {
  if (run.isEmpty) return;
  final singleManagement =
      runTools == 1 &&
      ManagementTool.of(run.whereType<ToolCallEvent>().first.toolName) != null;
  if (collapse && closed && runTools > 0 && !singleManagement) {
    blocks.add(SegmentBlock(run));
  } else {
    blocks.addAll(run.map(SingleBlock.new));
  }
}

/// 工作段折叠（UI 稿 §4.1，段边界对标 Claude Code
/// collapseReadSearchGroups）：连续的**已完结**（success/failure/denied）
/// 工具调用及夹在其间的已定稿思考构成一个工作段；段只在被正文
/// 「收尾」后才折叠——助手定稿正文、用户消息或状态变化出现时段
/// 结束并折叠成摘要块。仍在推进中的段（后面只是执行中的工具/
/// 流式文本，或列表末尾且 [running] 为 true）保持实况平铺，
/// 避免刚跑完的工具在任务还没说结论前就被收起。
/// [collapse] 关闭（侧边栏设置「自动折叠工作段」）时不折叠，
/// 所有事件平铺展示。
List<TimelineBlock> buildTimelineBlocks(
  List<AgentEvent> events, {
  bool collapse = true,
  bool running = false,
}) {
  final blocks = <TimelineBlock>[];
  var run = <AgentEvent>[];
  var runTools = 0;

  void flush({required bool closed}) {
    appendTimelineSegment(
      blocks,
      run,
      runTools,
      collapse: collapse,
      closed: closed,
    );
    run = [];
    runTools = 0;
  }

  for (final e in events) {
    final finishedTool =
        e is ToolCallEvent &&
        !isCompletionCard(e) &&
        (e.state == AgentToolCallState.success ||
            e.state == AgentToolCallState.failure ||
            e.state == AgentToolCallState.denied);
    final finishedReasoning = e is ReasoningEvent && !e.streaming;
    if (finishedTool) {
      run.add(e);
      runTools++;
    } else if (finishedReasoning || e is PlanUpdateEvent) {
      // 计划更新与思考同款：随段内联展示，不打断折叠。
      run.add(e);
    } else {
      // 正文/用户消息/状态变化收尾段 → 折叠；执行中工具、流式
      // 文本等实况事件只是暂断，段保持展开。
      final closes =
          (e is AssistantTextEvent && !e.streaming) ||
          (isCompletionCard(e) &&
              (e as ToolCallEvent).state != AgentToolCallState.running) ||
          e is UserMessageEvent ||
          e is StatusChangeEvent;
      flush(closed: closes);
      blocks.add(SingleBlock(e));
    }
  }
  // 列表末尾：任务仍在跑说明段还没收尾，保持实况；已结束则折叠。
  flush(closed: !running);
  return blocks;
}
