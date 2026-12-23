import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/app/di/agent_workspace_access.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_providers.dart';
import 'package:aetherlink_flutter/features/agent/application/timeline_blocks.dart';
import 'package:aetherlink_flutter/features/agent/application/workbench_files.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_event.dart';

/// 文件列表推导：每个任务一个增量折叠器，事件 delta 只重扫尾部未完结
/// 段；列表无变化时返回同一实例，依赖方不会被无关 delta 重建。
final _agentFilesFoldProvider = Provider.autoDispose
    .family<AgentFilesFold, String>((ref, taskId) => AgentFilesFold());

final agentFilesProvider = Provider.autoDispose
    .family<List<AgentFileEntry>, String>((ref, taskId) {
      final fold = ref.watch(_agentFilesFoldProvider(taskId));
      final events =
          ref.watch(agentTaskEventsProvider(taskId)).value ??
          const <AgentEvent>[];
      return fold.fold(events);
    });

/// 文件内容（成品）读取：seq 变化（同一文件再次写入）自动失效重读。
final agentFileContentProvider = FutureProvider.autoDispose
    .family<String, (String?, String, int)>((ref, args) async {
      final (workspaceId, path, _) = args;
      final link = ref.keepAlive();
      try {
        return await readAgentWorkspaceDoc(ref, workspaceId, path);
      } finally {
        link.close();
      }
    });

/// 同一文件只挂在最后一次写入对应的完成卡片上，旧卡片不能冒充历史版本。
final completedHtmlFilesProvider = Provider.autoDispose
    .family<Map<String, List<AgentFileEntry>>, String>((ref, taskId) {
      final files = ref
          .watch(agentFilesProvider(taskId))
          .where((f) => f.isHtml && f.state == AgentFileState.done)
          .toList();
      if (files.isEmpty) return const {};
      // 只有文件变化或新卡片成功时才重新分组，避免每个正文片段重建历史卡片。
      final taskEvents = agentTaskEventsProvider(taskId);
      ref.watch(
        taskEvents.select(
          (state) => state.value?.reversed.where(_isCompleted).firstOrNull?.id,
        ),
      );
      final events = ref.read(taskEvents).value ?? const <AgentEvent>[];
      return groupCompletedHtmlFiles(events, files);
    });

bool _isCompleted(AgentEvent event) =>
    event is ToolCallEvent &&
    isCompletionCard(event) &&
    event.state == AgentToolCallState.success;

Map<String, List<AgentFileEntry>> groupCompletedHtmlFiles(
  List<AgentEvent> events,
  List<AgentFileEntry> newestFirst,
) {
  final result = <String, List<AgentFileEntry>>{};
  String? completion;
  var startsTurn = false;
  var i = 0;
  for (final event in events.reversed) {
    if (i >= newestFirst.length) break;
    if (_isCompleted(event)) {
      completion = event.id;
    } else if (event is CheckpointEvent && startsTurn) {
      // 追加指令消费后也会清除 queued，只有新一轮提交前会写入锚点。
      completion = null;
    }
    if (event is! StatusChangeEvent) {
      startsTurn = event is UserMessageEvent && event.replyToQuestionId == null;
    }
    while (i < newestFirst.length && newestFirst[i].seq >= event.seq) {
      final file = newestFirst[i++];
      if (completion != null) (result[completion] ??= []).add(file);
    }
  }
  return result;
}
