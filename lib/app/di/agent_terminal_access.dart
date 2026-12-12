import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/features/workspace/application/workspace_backend_provider.dart';
import 'package:aetherlink_flutter/features/workspace/application/workspace_session_pool.dart';
import 'package:aetherlink_flutter/features/workspace/application/workspace_store.dart';
import 'package:aetherlink_flutter/features/workspace/domain/workspace.dart';
import 'package:aetherlink_flutter/features/workspace/domain/workspace_session_protocol.dart';

export 'package:aetherlink_flutter/features/workspace/application/workspace_view_providers.dart'
    show terminalFontSizeProvider;
export 'package:aetherlink_flutter/features/workspace/application/workspace_session_pool.dart'
    show
        PooledWorkspaceSession,
        SessionOwner,
        SessionRecovery,
        SessionPurpose,
        WorkspaceSessionException,
        WorkspaceSessionPoolManager;

/// 智能体工作台「终端」tab 的组合 seam（import-boundary Rule 3：agent
/// 不得直接 import workspace 的 application——AI 会话池经 composition
/// root 暴露）。会话生命周期归会话池 / AI 管，工作台只围观 / 接管输入。
final agentSessionPoolManagerProvider = Provider<WorkspaceSessionPoolManager>(
  (ref) => ref.watch(workspaceSessionPoolManagerProvider),
);

/// 任务绑定工作区的终端可执行能力（区分可执行、纯 SAF 不支持命令执行、工作区已移除）。
typedef AgentTerminalCapability = ({bool canExec, String? unavailableReason});

final agentTerminalCapabilityProvider = Provider.autoDispose
    .family<AgentTerminalCapability, String>((ref, workspaceId) {
      if (workspaceId.isEmpty) {
        return (canExec: false, unavailableReason: '当前话题尚未绑定工作区，无法使用终端。');
      }
      final workspaces = ref.watch(workspaceStoreProvider).value;
      if (workspaces == null) {
        return (canExec: true, unavailableReason: null);
      }
      final workspace = workspaces
          .where((w) => w.id == workspaceId)
          .firstOrNull;
      if (workspace == null) {
        return (
          canExec: false,
          unavailableReason: '任务绑定的工作区已被移除\n请在侧栏切换工作区后再使用终端',
        );
      }
      final backend = ref.watch(workspaceBackendProvider(workspace));
      if (!backend.capabilities.canExec) {
        return (
          canExec: false,
          unavailableReason:
              '当前工作区不支持命令执行（纯 SAF 本地目录）\n请切换到内置终端（PRoot）、SSH 或 Termux 工作区',
        );
      }
      return (canExec: true, unavailableReason: null);
    });

/// 终端池归智能体会话所有。工作区相同不意味着能看到另一话题的终端。
List<PooledWorkspaceSession> agentAliveSessions(
  WorkspaceSessionPoolManager manager,
  String workspaceId,
  String taskId,
) => manager.taskSessions(taskId, workspaceId);

/// 手动创建的终端与本话题的 AI 共用。
Future<PooledWorkspaceSession> createAgentTerminalSession(
  WidgetRef ref,
  String workspaceId, {
  required String taskId,
  String? name,
}) async {
  final manager = ref.read(agentSessionPoolManagerProvider);
  final valid = manager.taskGuard(taskId, workspaceId);
  final workspaces = await ref.read(workspaceStoreProvider.future);
  if (!ref.context.mounted || !valid()) {
    throw const WorkspaceSessionException('话题或工作区已变化');
  }
  final workspace = workspaces.where((w) => w.id == workspaceId).firstOrNull;
  if (workspace == null) {
    throw const WorkspaceSessionException('任务绑定的工作区不存在或已被移除');
  }
  final backend = ref.read(workspaceBackendProvider(workspace));
  if (!backend.capabilities.canExec) {
    throw const WorkspaceSessionException(
      '该工作区的后端不支持终端（仅内置终端 / SSH / Termux 支持）',
    );
  }
  return manager
      .poolFor(
        backend,
        taskId: taskId,
        workspaceLabel: workspace.name,
        workspaceId: workspace.id,
        configKey: workspaceConfigKey(
          backendType: workspace.backendType.name,
          root: workspace.root,
          connectionId: workspace.connectionId,
          scope: workspace.scope.name,
          isolatedHome: workspace.isolatedHome,
        ),
      )
      .create(
        name: name,
        workingDirectory: workspace.root,
        isCanceled: () =>
            !ref.context.mounted ||
            !valid() ||
            !(ref
                    .read(workspaceStoreProvider)
                    .value
                    ?.any(
                      (w) =>
                          w.id == workspaceId &&
                          w.root == workspace.root &&
                          w.connectionId == workspace.connectionId &&
                          w.scope == workspace.scope &&
                          w.backendType == workspace.backendType &&
                          w.isolatedHome == workspace.isolatedHome,
                    ) ??
                false),
        environment: workspaceTerminalEnvironment(workspace, automated: false),
        greeting: workspace.backendType == WorkspaceBackendType.prootLocal
            ? buildProotGreeting(name: workspace.name, root: workspace.root)
            : null,
        owner: SessionOwner.user,
      );
}
