import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/features/agent/application/agent_task_providers.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_task.dart';
import 'package:aetherlink_flutter/features/chat/application/streaming_registry.dart';

final windowsActivityProvider = Provider((ref) {
  final chats = ref.watch(
    streamingRegistryProvider.select((s) => s.liveByTopic.length),
  );
  final tasks = ref.watch(agentTasksProvider);
  var agents = 0;
  var approvals = 0;
  for (final task in tasks) {
    if (task.status == AgentTaskStatus.running) agents++;
    if (task.status == AgentTaskStatus.waitingApproval) approvals++;
  }
  return (chats: chats, agents: agents, approvals: approvals);
});
