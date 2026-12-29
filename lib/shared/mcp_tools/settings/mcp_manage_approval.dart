import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/app/di/mcp_binding_access.dart';
import 'package:aetherlink_flutter/app/di/mcp_management_access.dart';
import 'package:aetherlink_flutter/app/di/mcp_run_environment.dart';
import 'package:aetherlink_flutter/features/settings/domain/mcp_config_validator.dart';
import 'package:aetherlink_flutter/features/workspace/domain/workspace.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_server_kind.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/mcp_manage_request.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/mcp_manage_result.dart';

const kMcpProfileRequired = McpManageError(
  code: McpManageErrorCode.profileRequired,
  message: '需要有效的当前任务档案，未修改配置',
  stage: McpManageStage.validate,
);

const kMcpApprovalConflict = McpManageError(
  code: McpManageErrorCode.configConflict,
  message: '无法核对审批时的 MCP 目标或参数，已停止操作，请重新确认',
  stage: McpManageStage.validate,
);

/// 作用域同时绑定写入内容和执行前的目标状态。授权记录只保留摘要，不保存凭据。
String mcpManageScopeKey(
  Map<String, Object?> args, {
  McpServer? server,
  Workspace? workspace,
  String? profileId,
  Set<String> references = const {},
}) {
  final action = args['action']?.toString().trim().toLowerCase();
  final target = jsonEncode([
    {...args, 'action': action},
    server?.toJson(),
    profileId,
    references.toList()..sort(),
    if (workspace != null)
      [
        workspace.id,
        workspace.backendType.name,
        workspace.connectionId,
        workspace.root,
        workspace.scope.name,
        workspace.isolatedHome,
      ],
  ]);
  return 'manage_mcp::$action::${sha256.convert(utf8.encode(target))}';
}

/// 新增时 server 是待保存的草稿，其余操作保存审批前的原配置。
class McpApprovalSnapshot {
  const McpApprovalSnapshot._(
    this.server,
    this.workspace,
    this.scopeKey,
    this.profileId,
    this.profileName,
    this.references, {
    this.externalTool,
  });

  factory McpApprovalSnapshot.external(McpServer server, String tool) {
    final key = jsonEncode([server.toJson(), tool]);
    return McpApprovalSnapshot._(
      server,
      null,
      'external::${sha256.convert(utf8.encode(key))}',
      null,
      null,
      const {},
      externalTool: tool,
    );
  }

  final String? externalTool;
  final McpServer server;
  final Workspace? workspace;
  final String scopeKey;
  final String? profileId;
  final String? profileName;
  final Set<String> references;
}

typedef McpApprovalCheck = ({
  McpApprovalSnapshot? snapshot,
  McpManageError? error,
});

/// 失败与无需审批分开表示。读取失败、目标不唯一时不能按执行时的配置补授权。
Future<McpApprovalCheck> captureMcpApprovalSnapshot(
  Ref ref,
  Map<String, Object?> args, {
  McpTaskContext? task,
}) async {
  final parsed = McpManageRequest.parse(args);
  final request = parsed.request;
  if (request == null) return (snapshot: null, error: parsed.error);
  if (!request.requiresApproval) {
    return (snapshot: null, error: null);
  }
  try {
    final bindings = McpBindings(ref);
    final profile = request.needsProfile && task != null
        ? await bindings.profile(task.profileId)
        : null;
    if (request.needsProfile && profile == null) {
      return (snapshot: null, error: kMcpProfileRequired);
    }
    final servers = await McpManagementService(ref).listExternal();
    final isAdd = request.action == McpManageActions.add;
    final isNew = isAdd || request.isDraft;
    final isProbe =
        request.action == McpManageActions.test ||
        request.action == McpManageActions.restart ||
        request.refresh;
    final isUpdate = request.action == McpManageActions.update;
    final isEnable =
        request.action == McpManageActions.toggle && request.enabled == true;
    McpServer server;
    if (isNew) {
      final validation = validateMcpServerConfig(
        id: 'draft',
        name: request.name ?? (request.isDraft ? '草稿' : ''),
        config: request.config ?? const {},
        isActive: request.enabled ?? true,
      );
      if (validation.server == null) {
        return (
          snapshot: null,
          error: McpManageError(
            code: McpManageErrorCode.invalidConfig,
            message: validation.summary,
            stage: McpManageStage.validate,
          ),
        );
      }
      server = validation.server!;
      if (isAdd && servers.any((s) => s.name == server.name)) {
        return (
          snapshot: null,
          error: const McpManageError(
            code: McpManageErrorCode.nameConflict,
            message: '已有同名服务器，请使用 update 或更换名称',
          ),
        );
      }
    } else {
      final located = McpManagementService.locate(
        servers,
        id: request.id,
        name: request.name,
      );
      if (located.server == null) return (snapshot: null, error: located.error);
      server = located.server!;
    }

    if ((request.refresh || request.action == McpManageActions.restart) &&
        !server.isActive) {
      return (
        snapshot: null,
        error: const McpManageError(
          code: McpManageErrorCode.serverDisabled,
          message: '服务器已停用，可用 test 隔离验证',
        ),
      );
    }
    final references = request.action == McpManageActions.remove
        ? await bindings.references(server.id)
        : <String>{};
    if (isProbe && !isNew) {
      final validation = validateMcpServerConfig(
        id: server.id,
        name: server.name,
        config: mcpConfigViewOf(server),
      );
      if (!validation.isValid) {
        return (
          snapshot: null,
          error: McpManageError(
            code: McpManageErrorCode.invalidConfig,
            message: validation.summary,
            stage: McpManageStage.validate,
          ),
        );
      }
    }
    Workspace? workspace;
    final useSavedWorkspace =
        (isUpdate || isEnable || isProbe) &&
        server.isStdio &&
        (server.workspaceId?.isNotEmpty ?? false) &&
        !(isUpdate && request.workspace != null);
    if (!isNew &&
        (isProbe || isEnable) &&
        server.isStdio &&
        !useSavedWorkspace &&
        !canRunMcpLocally(ref)) {
      return (
        snapshot: null,
        error: const McpManageError(
          code: McpManageErrorCode.workspaceUnavailable,
          message: '未绑定可执行的工作区，请用 update 指定 workspace',
        ),
      );
    }
    if ((isNew && server.isStdio) ||
        (isUpdate && request.workspace != null) ||
        useSavedWorkspace) {
      final resolved = await resolveMcpWorkspace(
        ref,
        useSavedWorkspace ? server.workspaceId : request.workspace,
        byIdOnly: useSavedWorkspace,
      );
      if (resolved.error != null) {
        return (snapshot: null, error: resolved.error);
      }
      workspace = resolved.workspace;
      if (isNew) server = server.copyWith(workspaceId: workspace?.id);
    }
    return (
      snapshot: McpApprovalSnapshot._(
        server,
        workspace,
        mcpManageScopeKey(
          args,
          server: server,
          workspace: workspace,
          profileId: profile?.id,
          references: references,
        ),
        profile?.id,
        profile?.name,
        references,
      ),
      error: null,
    );
  } on Object {
    return (snapshot: null, error: kMcpApprovalConflict);
  }
}
