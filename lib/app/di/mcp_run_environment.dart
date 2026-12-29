import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/core/platform/platform_providers.dart';
import 'package:aetherlink_flutter/features/workspace/application/primary_terminal_store.dart';
import 'package:aetherlink_flutter/features/workspace/application/workspace_store.dart';
import 'package:aetherlink_flutter/features/workspace/domain/primary_terminal.dart';
import 'package:aetherlink_flutter/features/workspace/domain/workspace.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/mcp_manage_result.dart';

/// 桌面端可不经工作区、直接在本机拉起 stdio 进程。
bool canRunMcpLocally(Ref ref) => ref.read(deviceInfoApiProvider).isDesktop;

/// stdio 可用的运行环境：有 shell 的工作区（SAF 无终端，排除）。
Future<List<Workspace>> mcpExecWorkspaces(Ref ref) async => (await ref.read(
  workspaceStoreProvider.future,
)).where((w) => w.backendType != WorkspaceBackendType.localSaf).toList();

/// 缺省自动选运行环境：优先默认主终端同后端（同连接）的工作区，
/// 其次最近打开的可执行工作区；都没有返回 null。
Future<Workspace?> defaultMcpWorkspace(Ref ref) async {
  final candidates = await mcpExecWorkspaces(ref);
  if (candidates.isEmpty) return null;
  PrimaryTerminal? primary;
  try {
    primary = await ref.read(primaryTerminalStoreProvider.future);
  } catch (_) {}
  final p = primary;
  if (p != null) {
    final matched = candidates
        .where(
          (w) =>
              w.backendType == p.type &&
              (p.connectionId == null || w.connectionId == p.connectionId),
        )
        .firstOrNull;
    if (matched != null) return matched;
  }
  return candidates.first;
}

/// 解析 stdio 运行环境：显式指定失效时报错，不静默换到其他主机；
/// 缺省时桌面端直接在本机运行，移动端自动选可执行工作区。
Future<({Workspace? workspace, McpManageError? error})> resolveMcpWorkspace(
  Ref ref,
  String? requested, {
  bool byIdOnly = false,
}) async {
  if (requested != null && requested.isNotEmpty) {
    final candidates = await mcpExecWorkspaces(ref);
    final byId = candidates.where((w) => w.id == requested).firstOrNull;
    final byName = candidates.where((w) => !byIdOnly && w.name == requested);
    if (byId == null && byName.length > 1) {
      return (
        workspace: null,
        error: const McpManageError(
          code: McpManageErrorCode.ambiguousTarget,
          message: '存在同名运行环境，请使用工作区 ID',
        ),
      );
    }
    final match = byId ?? byName.firstOrNull;
    if (match == null) {
      return (
        workspace: null,
        error: McpManageError(
          code: McpManageErrorCode.workspaceUnavailable,
          message: '找不到运行环境「$requested」（用 action=workspaces 查看可用工作区）',
        ),
      );
    }
    return (workspace: match, error: null);
  }
  if (canRunMcpLocally(ref)) return (workspace: null, error: null);
  final auto = await defaultMcpWorkspace(ref);
  if (auto == null) {
    return (
      workspace: null,
      error: const McpManageError(
        code: McpManageErrorCode.workspaceUnavailable,
        message:
            'stdio 服务器需要运行环境，但当前没有可执行的工作区'
            '（proot / Termux / SSH）；请用户先到工作区页打开一个。',
      ),
    );
  }
  return (workspace: auto, error: null);
}
