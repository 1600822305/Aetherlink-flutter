import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/features/agent/application/agent_providers.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_tool_detail.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_models.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_event.dart';

/// 单次倒序 O(E) 扫描计算任务内全部检查点的派生统计：
/// - 共享路径 Set，仅保存每个检查点的文件数整数，不做集合克隆；
/// - 按各仓库独立去重 commit 计数判断 ref 过期（消除多仓局部变化与截断误判）；
/// - 同步推算区间 `[ckpt.seq, 最新]` 内是否存在有效文件快照（对齐跨轮回滚语义）。
Map<String, CheckpointStats> computeCheckpointStats(List<AgentEvent> events) {
  var totalCheckpoints = 0;
  for (final e in events) {
    if (e is CheckpointEvent) totalCheckpoints++;
  }
  if (totalCheckpoints == 0) return const {};

  final result = <String, CheckpointStats>{};
  var messagesAfter = 0;
  final changedFilesAfter = <String>{};
  final newerCommitsByRepo = <String, Set<String>>{};
  var nextNumber = totalCheckpoints;

  for (var i = events.length - 1; i >= 0; i--) {
    final e = events[i];
    switch (e) {
      case CheckpointEvent():
        var expired = false;
        for (final MapEntry(key: repo, value: sha) in e.commits.entries) {
          if (sha.isEmpty) continue;
          final newer = newerCommitsByRepo[repo];
          if (newer == null || newer.isEmpty) continue;
          final distinctNewer = newer.contains(sha)
              ? newer.length - 1
              : newer.length;
          if (distinctNewer >= kMaxCheckpointRefsPerTask) {
            expired = true;
            break;
          }
        }
        final hasEffective =
            e.commits.isNotEmpty ||
            newerCommitsByRepo.values.any((s) => s.isNotEmpty);
        result[e.id] = CheckpointStats(
          number: nextNumber--,
          fileCount: changedFilesAfter.length,
          messageCount: messagesAfter,
          isExpired: expired,
          hasEffectiveFileSnapshot: hasEffective,
        );
        for (final MapEntry(key: repo, value: sha) in e.commits.entries) {
          if (sha.isEmpty) continue;
          (newerCommitsByRepo[repo] ??= <String>{}).add(sha);
        }
      case UserMessageEvent() || AssistantTextEvent():
        messagesAfter++;
      case ToolCallEvent(state: AgentToolCallState.success):
        changedFilesAfter.addAll(
          toolChangedFilePaths(
            e.toolName,
            e.argsDetail ?? '',
            resultText: e.resultDetail,
          ),
        );
      default:
        break;
    }
  }
  return result;
}

/// 任务内全部检查点的派生统计（按事件流缓存；CheckpointTile 通过 `.select` 订阅单条）。
final agentTaskCheckpointStatsProvider =
    Provider.family<Map<String, CheckpointStats>, String>((ref, taskId) {
      final events = ref.watch(agentTaskEventsProvider(taskId)).value;
      if (events == null || events.isEmpty) return const {};
      return computeCheckpointStats(events);
    });

/// 正在后台/按需补拍 git 快照的检查点事件 id 集合（响应式驱动 UI）。
class AgentSnapshottingCheckpointsNotifier extends Notifier<Set<String>> {
  @override
  Set<String> build() => const {};

  void add(String checkpointEventId) {
    if (state.contains(checkpointEventId)) return;
    state = {...state, checkpointEventId};
  }

  void remove(String checkpointEventId) {
    if (!state.contains(checkpointEventId)) return;
    state = {
      for (final id in state)
        if (id != checkpointEventId) id,
    };
  }
}

final agentSnapshottingCheckpointsProvider =
    NotifierProvider<AgentSnapshottingCheckpointsNotifier, Set<String>>(
      AgentSnapshottingCheckpointsNotifier.new,
    );
