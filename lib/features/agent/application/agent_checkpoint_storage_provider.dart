import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/app/di/agent_checkpoint_access.dart'
    show agentCheckpointStorageManagerProvider;
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_models.dart';

/// 全部已配置工作区的检查点存储占用统计（设置页消费）。
final agentCheckpointStorageSummariesProvider =
    FutureProvider.autoDispose<List<CheckpointStorageSummary>>((ref) {
      return ref.read(agentCheckpointStorageManagerProvider).inspectAll();
    });

/// 清理单个工作区的历史检查点并刷新统计。
Future<void> clearWorkspaceCheckpointStorage(
  WidgetRef ref,
  String workspaceId,
) async {
  await ref
      .read(agentCheckpointStorageManagerProvider)
      .clearWorkspace(workspaceId);
  ref.invalidate(agentCheckpointStorageSummariesProvider);
}

/// 一键清理全部工作区的历史检查点并刷新统计。
Future<void> clearAllCheckpointStorage(WidgetRef ref) async {
  await ref.read(agentCheckpointStorageManagerProvider).clearAll();
  ref.invalidate(agentCheckpointStorageSummariesProvider);
}
