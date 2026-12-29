import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/app/di/mcp_connection_access.dart';
import 'package:aetherlink_flutter/app/di/mcp_management_access.dart';
import 'package:aetherlink_flutter/app/di/mcp_run_environment.dart';
import 'package:aetherlink_flutter/core/utils/id_generator.dart';
import 'package:aetherlink_flutter/features/settings/domain/mcp_config_validator.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_tool.dart';
import 'package:aetherlink_flutter/shared/mcp_client/connection/mcp_server_runtime.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_redaction.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_server_kind.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/mcp_manage_approval.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/mcp_manage_request.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/mcp_manage_result.dart';

/// `manage_mcp`：让模型自助管理外部 MCP 服务器（全局配置，与设置页
/// 同一份存储）。单一工具 + 最小 schema，详细参数格式与操作流程放在
/// 内置技能「MCP 服务器管理」里按需 read_skill 加载（渐进披露，
/// 不占常驻上下文）。写操作走 HITL 审批。
///
/// 名字不能用 `mcp_` 单下划线前缀：Anthropic 把它视为伪装的 Claude Code
/// MCP 工具名（官方格式是 `mcp__server__tool` 双下划线），OAuth 通道
/// 会整个请求 400（invalid_request_error 判定为第三方应用）。
const String kMcpManageToolName = 'manage_mcp';

const McpToolDefinition kMcpManageToolDefinition = McpToolDefinition(
  name: kMcpManageToolName,
  description:
      '管理外部 MCP 服务器（全局配置）：list 列出 / workspaces 列出 stdio '
      '可用运行环境 / validate 校验配置 / add 添加 / update 局部更新 / '
      'toggle 启停 / remove 删除。add/update 的 config 格式与完整流程见'
      '内置技能「MCP 服务器管理」（先 read_skill 再调用）。',
  inputSchema: {
    'type': 'object',
    'properties': {
      'action': {
        'type': 'string',
        'enum': McpManageActions.all,
        'description': '操作类型',
      },
      'id': {
        'type': 'string',
        'description': 'update/toggle/remove 定位用服务器 id（优先使用）',
      },
      'name': {
        'type': 'string',
        'description': 'add 必填：服务器名称；update/toggle/remove 可用名称（须唯一）',
      },
      'config': {
        'type': 'object',
        'description':
            'add 必填、update 为局部补丁：服务器配置（Claude Desktop '
            'mcpServers 条目格式，详见技能）',
      },
      'workspace': {
        'type': 'string',
        'description':
            'stdio 可选：运行环境工作区（id 或名称，用 workspaces 查看）；'
            '缺省自动选（主终端后端优先）',
      },
      'enabled': {
        'type': 'boolean',
        'description': 'toggle 必填：是否启用；add 时可选（默认 true，添加后立即启用）',
      },
    },
    'required': ['action'],
  },
);

/// 只读操作免审批；其余（含未知 action）都要用户确认。
bool mcpManageNeedsConfirmation(Map<String, Object?> args) {
  final action = args['action']?.toString().trim().toLowerCase();
  return !McpManageActions.readOnly.contains(action);
}

/// 审批卡摘要：展示操作、目标与脱敏后的配置要点，不回显凭据值。
String mcpManageConfirmSummary(
  Map<String, Object?> args, {
  McpApprovalSnapshot? snapshot,
}) {
  final action = args['action']?.toString().trim().toLowerCase();
  final target = snapshot?.server.name ?? args['name'] ?? args['id'] ?? '';
  final head = switch (action) {
    McpManageActions.add => '添加 MCP 服务器「$target」',
    McpManageActions.update => '修改 MCP 服务器「$target」',
    McpManageActions.remove => '删除 MCP 服务器「$target」',
    McpManageActions.toggle =>
      '${args['enabled'] == false ? '停用' : '启用'} MCP 服务器「$target」',
    _ => '管理 MCP 服务器: ${action ?? '未知操作'}',
  };
  final workspace = snapshot?.workspace;
  final server = snapshot?.server;
  final patch = args['config'];
  final config = server == null
      ? patch
      : action == McpManageActions.update && patch is Map
      ? mergeMcpConfigView(
          mcpConfigViewOf(server),
          patch.cast<String, Object?>(),
        ).config
      : mcpConfigViewOf(server);
  final detail = _confirmDetail({
    ...args,
    'config': config,
    if (server != null && action != McpManageActions.add) 'id': server.id,
    if (workspace != null)
      'workspace':
          '${workspace.name} (${workspace.backendType.name} · ${workspace.id})'
    else if (server != null && config is Map && config['command'] != null)
      'workspace': server.workspaceId ?? '本机',
    if (action == McpManageActions.add) 'enabled': args['enabled'] ?? true,
  });
  return redactMcpText(detail.isEmpty ? head : '$head\n$detail');
}

/// 审批卡里的配置要点：运行环境、启动程序、参数摘要、环境变量键名、
/// 全局启用与影响范围。敏感值统一走脱敏视图。
String _confirmDetail(Map<String, Object?> args) {
  final lines = <String>[];
  final rawConfig = args['config'];
  final config = rawConfig is Map
      ? rawConfig.map((k, v) => MapEntry(k.toString(), v))
      : const <String, Object?>{};
  final action = args['action']?.toString().trim().toLowerCase();

  if (action != McpManageActions.add && args['id'] is String) {
    lines.add('服务器 ID    ${args['id']}');
  }
  final command = config['command'];
  if (command is String && command.isNotEmpty) {
    lines.add('启动程序    $command');
  }
  final args_ = config['args'];
  if (args_ is List && args_.isNotEmpty) {
    final redacted = redactMcpCommandArgs(args_.map((e) => '$e').toList());
    lines.add('启动参数    ${redacted?.join(' ') ?? ''}');
  }
  final url = config['url'] ?? config['baseUrl'];
  if (url is String && url.isNotEmpty) {
    lines.add('远程目标    ${redactMcpUrl(url)}');
  }
  final env = config['env'];
  if (env is Map && env.isNotEmpty) {
    lines.add('环境变量    ${env.keys.join('、')}（仅显示键名）');
  }
  final headers = config['headers'];
  if (headers is Map && headers.isNotEmpty) {
    lines.add('请求头      ${headers.keys.join('、')}（仅显示键名）');
  }
  final workspace = args['workspace'];
  if (workspace is String && workspace.isNotEmpty) {
    lines.add('运行环境    $workspace');
  } else if (command is String && command.isNotEmpty) {
    lines.add('运行环境    缺省自动选择');
  }
  if (action == McpManageActions.add && args['enabled'] is bool) {
    lines.add('全局启用    ${args['enabled'] == true ? '是' : '否'}');
  }
  if (action == McpManageActions.remove || action == McpManageActions.toggle) {
    lines.add('影响范围    所有使用该服务器的对话与任务');
  }
  return lines.join('\n');
}

Future<McpToolResult> runMcpManageTool(
  Ref ref,
  Map<String, Object?> args, {
  McpApprovalSnapshot? approvalSnapshot,
}) async {
  final parsed = McpManageRequest.parse(args);
  final request = parsed.request;
  if (request == null) return mcpManageError(parsed.error!);
  // 档案接入（attach）属于阶段 2：现在显式要求接入时必须拒绝，而不是
  // 静默按全局添加处理，否则模型会以为工具已对当前任务可用。
  if (args['attach'] != null) {
    return mcpManageError(
      const McpManageError(
        code: McpManageErrorCode.profileRequired,
        message:
            '当前还没有任务档案上下文，暂不支持 attach；请先保存配置，'
            '再到档案页接入该服务器',
        stage: McpManageStage.parse,
      ),
    );
  }

  final service = McpManagementService(ref);
  try {
    if (!McpManageActions.readOnly.contains(request.action)) {
      if (approvalSnapshot == null) return mcpManageError(kMcpApprovalConflict);
      final check = await captureMcpApprovalSnapshot(ref, args);
      if (check.snapshot?.scopeKey != approvalSnapshot.scopeKey) {
        return mcpManageError(kMcpApprovalConflict);
      }
    }
    switch (request.action) {
      case McpManageActions.list:
        return await _list(ref, service);
      case McpManageActions.workspaces:
        return await _workspaces(ref);
      case McpManageActions.validate:
        return await _validate(ref, service, request);
      case McpManageActions.add:
        return await _add(ref, service, approvalSnapshot!);
      case McpManageActions.update:
        return await _update(ref, service, request, approvalSnapshot!);
      case McpManageActions.toggle:
        return await _toggle(
          ref,
          service,
          request.enabled!,
          approvalSnapshot!.server,
        );
      case McpManageActions.remove:
        return await _remove(ref, service, approvalSnapshot!.server);
    }
    return mcpManageError(
      McpManageError(
        code: McpManageErrorCode.unknownError,
        message: '未处理的 action: ${request.action}',
      ),
    );
  } on Object catch (error) {
    return mcpManageError(
      McpManageError(
        code: McpManageErrorCode.unknownError,
        message: 'mcp_manage 执行失败: $error',
      ),
    );
  }
}

/// 摘要：稳定 ID、名称、类型、启用状态与运行快照。不回传完整命令、参数、
/// URL 与描述（配置细节由 `get` 提供），凭据类字段一律不出现在结果里。
Map<String, Object?> _summary(McpServer s, McpServerStatus status) => {
  'id': s.id,
  'name': s.name,
  'type': s.type.name,
  'isActive': s.isActive,
  'enabled': s.isActive,
  'runtime': status.name,
  if (s.workspaceId != null && s.workspaceId!.isNotEmpty)
    'workspaceId': s.workspaceId,
};

McpServerStatus _statusOf(Ref ref, String id) =>
    ref.read(mcpConnectionManagerProvider).stateOf(id).status;

Future<McpToolResult> _list(Ref ref, McpManagementService service) async {
  final servers = await service.listExternal();
  return mcpManageOk([
    for (final server in servers) _summary(server, _statusOf(ref, server.id)),
  ]);
}

Future<McpToolResult> _workspaces(Ref ref) async {
  final candidates = await mcpExecWorkspaces(ref);
  final auto = canRunMcpLocally(ref) ? null : await defaultMcpWorkspace(ref);
  return mcpManageOk({
    'workspaces': [
      for (final w in candidates)
        {
          'id': w.id,
          'name': w.name,
          'backend': w.backendType.name,
          if (w.id == auto?.id) 'default': true,
        },
    ],
    if (canRunMcpLocally(ref))
      'hint': '桌面端：add 不传 workspace 即在本机直接运行，无需工作区。'
    else if (candidates.isEmpty)
      'hint': '没有可执行的工作区（proot / Termux / SSH），请用户先到工作区页打开一个。',
  });
}

Future<McpToolResult> _validate(
  Ref ref,
  McpManagementService service,
  McpManageRequest request,
) async {
  final name = request.name;
  final config = request.config;
  if (name == null || name.isEmpty) {
    return mcpManageError(
      const McpManageError(
        code: McpManageErrorCode.invalidConfig,
        message: 'validate 需要 name',
        stage: McpManageStage.parse,
      ),
    );
  }
  if (config == null) {
    return mcpManageError(
      const McpManageError(
        code: McpManageErrorCode.invalidConfig,
        message: 'validate 需要 config 对象（格式见内置技能「MCP 服务器管理」）',
        stage: McpManageStage.parse,
      ),
    );
  }

  final validation = validateMcpServerConfig(
    id: 'draft',
    name: name,
    config: config,
  );
  final draft = validation.server;
  if (draft == null) {
    return mcpManageError(
      McpManageError(
        code: McpManageErrorCode.invalidConfig,
        message: validation.summary,
        stage: McpManageStage.validate,
      ),
    );
  }

  String? runEnvironment;
  if (draft.isStdio) {
    final resolved = await resolveMcpWorkspace(ref, request.workspace);
    if (resolved.error != null) return mcpManageError(resolved.error!);
    runEnvironment = resolved.workspace?.name ?? '本机';
  }

  final existing = await service.listExternal();
  final conflict = existing.where((s) => s.name == name).firstOrNull;
  return mcpManageOk({
    'valid': true,
    'name': name,
    'type': draft.type.name,
    if (runEnvironment != null) 'runEnvironment': runEnvironment,
    'nameConflict': conflict != null,
    if (conflict != null) 'conflictId': conflict.id,
    'nextAction': conflict == null ? 'add' : 'update',
  });
}

Future<McpToolResult> _add(
  Ref ref,
  McpManagementService service,
  McpApprovalSnapshot approval,
) async {
  final draft = approval.server;
  final runEnv = approval.workspace;
  final result = await service.add(
    draft.copyWith(id: generateId('mcp')),
    startWhenEnabled: true,
  );
  final saved = result.server;
  if (saved == null) return mcpManageError(result.error!);

  final status = _statusOf(ref, saved.id);
  return mcpManageOk({
    'added': _summary(saved, status),
    'id': saved.id,
    'name': saved.name,
    'configured': true,
    'enabled': saved.isActive,
    'runtime': status.name,
    if (draft.isStdio) 'runEnvironment': runEnv?.name ?? '本机',
    'nextAction': 'validate',
    'hint':
        '已保存${saved.isActive ? '并启用' : '（未启用）'}。'
        '${runEnv != null ? '运行环境：${runEnv.name}。' : ''}'
        '启用不代表连接成功：stdio 进程按需拉起，失败可在设置页查看日志。',
  });
}

Future<McpToolResult> _update(
  Ref ref,
  McpManagementService service,
  McpManageRequest request,
  McpApprovalSnapshot approval,
) async {
  final patch = request.config ?? const <String, Object?>{};
  if (patch.isEmpty && request.name == null && request.workspace == null) {
    return mcpManageError(
      const McpManageError(
        code: McpManageErrorCode.invalidConfig,
        message: 'update 需要至少一个可更新字段（config / name / workspace）',
        stage: McpManageStage.parse,
      ),
    );
  }

  final result = await service.update(
    current: approval.server,
    patch: patch,
    name: request.name,
    applyWorkspace: request.workspace != null,
    workspaceId: approval.workspace?.id,
  );
  final saved = result.server;
  if (saved == null) return mcpManageError(result.error!);

  final status = _statusOf(ref, saved.id);
  return mcpManageOk({
    'updated': _summary(saved, status),
    'id': saved.id,
    'name': saved.name,
    'configured': true,
    'enabled': saved.isActive,
    'runtime': status.name,
    if (result.credentialsDropped) 'credentialsDropped': true,
    'nextAction': result.credentialsDropped ? 'update' : 'validate',
    'hint': result.credentialsDropped
        ? '目标已变更，旧凭据未自动带到新目标；请用 update 重新提供 headers / env。'
        : '已更新，ID 与未指定字段保持不变。',
  });
}

Future<McpToolResult> _toggle(
  Ref ref,
  McpManagementService service,
  bool enabled,
  McpServer current,
) async {
  final result = await service.setActive(current, isActive: enabled);
  final saved = result.server;
  if (saved == null) return mcpManageError(result.error!);

  return mcpManageOk({
    'id': saved.id,
    'name': saved.name,
    'isActive': saved.isActive,
    'enabled': saved.isActive,
    'runtime': _statusOf(ref, saved.id).name,
    if (saved.isActive && saved.isStdio)
      'hint': '已尝试拉起 stdio 进程；启动失败不会回滚开关，可在设置页查看日志。',
  });
}

Future<McpToolResult> _remove(
  Ref ref,
  McpManagementService service,
  McpServer current,
) async {
  final result = await service.remove(current);
  final removed = result.server;
  if (removed == null) return mcpManageError(result.error!);

  return mcpManageOk({
    'removed': _summary(removed, _statusOf(ref, removed.id)),
    'id': removed.id,
    'name': removed.name,
    'hint': '已删除配置，连接由连接池释放。',
  });
}
