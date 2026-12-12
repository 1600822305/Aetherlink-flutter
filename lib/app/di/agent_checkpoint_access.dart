import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/app/di/agent_workspace_access.dart';
import 'package:aetherlink_flutter/features/agent/data/git_batch_checkpoint_backend.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_backend.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_models.dart';
import 'package:aetherlink_flutter/features/workspace/application/workspace_git_status.dart';
import 'package:aetherlink_flutter/features/workspace/domain/workspace.dart';
import 'package:aetherlink_flutter/features/workspace/domain/workspace_backend.dart';

export 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_backend.dart';
export 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_models.dart';

/// 检查点后端组合根：将 workspace 层的 [WorkspaceBackend] 适配为
/// [CheckpointWorkspaceTarget]，注入 [GitBatchCheckpointBackend]。
final agentCheckpointBackendProvider = Provider<AgentCheckpointBackend>((ref) {
  return GitBatchCheckpointBackend(
    resolveTarget: (workspaceId) async {
      // 检查点/回滚是破坏性操作，绑定解析失败不回退到其他工作区。
      final resolved = await resolveAgentWorkspace(
        ref,
        workspaceId,
        allowFallback: false,
      );
      if (resolved == null) {
        return (target: null, unavailableReason: '绑定的工作区不可用（未绑定或已被移除）');
      }
      final (workspace, backend) = resolved;
      return (
        target: _WorkspaceBackendCheckpointTarget(workspace, backend),
        unavailableReason: null,
      );
    },
  );
});

/// 批量清理多个任务的检查点 ref 与影子索引（删任务 / 删档案联动）：
/// 按 workspaceId 分组，每个工作区仅触发 1 次批量 `exec`。
Future<void> cleanupAgentCheckpointTasks(
  Ref ref,
  List<({String taskId, String? workspaceId, Iterable<String> knownRepoRoots})>
  tasks,
) async {
  if (tasks.isEmpty) return;
  final backend = ref.read(agentCheckpointBackendProvider);
  final groupedIds = <String?, List<String>>{};
  final groupedRoots = <String?, Set<String>>{};
  for (final item in tasks) {
    final wsId = item.workspaceId != null && item.workspaceId!.isNotEmpty
        ? item.workspaceId
        : null;
    if (wsId == null) continue;
    (groupedIds[wsId] ??= []).add(item.taskId);
    (groupedRoots[wsId] ??= <String>{}).addAll(item.knownRepoRoots);
  }
  for (final entry in groupedIds.entries) {
    await backend.cleanupTasks(
      workspaceId: entry.key,
      taskIds: entry.value,
      knownRepoRoots: groupedRoots[entry.key] ?? const {},
    );
  }
}

class _WorkspaceBackendCheckpointTarget implements CheckpointWorkspaceTarget {
  const _WorkspaceBackendCheckpointTarget(this._workspace, this._backend);

  final Workspace _workspace;
  final WorkspaceBackend _backend;

  @override
  String get workspaceId => _workspace.id;

  @override
  String get workspaceRoot => _workspace.root;

  @override
  bool get canExec => _backend.capabilities.canExec;

  @override
  Future<CheckpointExecResult> exec(
    String command, {
    String? workingDirectory,
    Duration? timeout,
    Future<void>? cancelSignal,
  }) async {
    final res = await _backend.exec(
      command,
      workingDirectory: workingDirectory,
      timeout: timeout,
      cancelSignal: cancelSignal,
    );
    return CheckpointExecResult(
      stdout: res.stdout,
      stderr: res.stderr,
      exitCode: res.exitCode,
      timedOut: res.timedOut,
      canceled: res.canceled,
    );
  }

  @override
  Future<CheckpointRepoDiscovery> discoverRepos({
    Future<void>? cancelSignal,
  }) async {
    final res = await discoverGitReposDetailed(
      _backend,
      _workspace.root,
      cancelSignal: cancelSignal,
    );
    return CheckpointRepoDiscovery(
      roots: res.roots,
      truncated: res.truncated,
      physicalRoot: res.physicalRoot,
    );
  }
}
