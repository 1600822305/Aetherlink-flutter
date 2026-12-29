import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/app/di/mcp_binding_access.dart';
import 'package:aetherlink_flutter/app/di/mcp_servers_access.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_server_kind.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_redaction.dart';
import 'package:aetherlink_flutter/features/chat/application/tools/tool_routes.dart';
import 'package:aetherlink_flutter/features/workspace/domain/workspace.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/browser/browser_tool.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/file_editor_tools.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/knowledge/knowledge_tools.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/mcp_bridge_tool.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/pptx/pptx_tools.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/mcp_manage_approval.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/mcp_manage_tool.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/settings_tools.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/skill_manage_tool.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/tool_auth_policy.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/terminal/terminal_tools.dart';

/// Whether this tool call must pause for user approval (HITL) before running:
/// settings tools with `confirm` permission, file-editor / knowledge /
/// terminal write-or-execute tools. [workspaces] 供终端工具按目标工作区的
/// scope 分级审批（双作用域设计稿 §3.2）。
bool toolNeedsConfirmation(
  ToolRoute route,
  String toolName,
  Map<String, Object?> args, {
  List<Workspace> workspaces = const [],
}) {
  final management = mcpManagementArgs(route, args);
  if (management != null) return mcpManageNeedsConfirmation(management);
  return route is RemoteToolRoute ||
      route is StdioToolRoute ||
      (route is SettingsToolRoute &&
          inferSettingsPermission(toolName) ==
              SettingsToolPermission.confirm) ||
      (route is SettingsToolRoute &&
          toolName == kSkillManageToolName &&
          skillManageNeedsConfirmation(args)) ||
      (route is FileEditorToolRoute && fileEditorNeedsConfirmation(toolName)) ||
      (route is KnowledgeToolRoute &&
          knowledgeToolNeedsConfirmation(toolName, args)) ||
      (route is TerminalToolRoute &&
          terminalToolNeedsConfirmation(
            toolName,
            args,
            workspaces: workspaces,
          )) ||
      (route is PptxToolRoute && pptxToolNeedsConfirmation(toolName, args)) ||
      (route is BuiltinToolRoute &&
          route.serverName == kBrowserServerName &&
          browserToolNeedsConfirmation(toolName, args)) ||
      (route is BridgeToolRoute &&
          _bridgeCallNeedsConfirmation(args, workspaces: workspaces));
}

/// 只解析设置助手的管理操作。同名的外部工具不享有此路由的授权。
Map<String, Object?>? mcpManagementArgs(
  ToolRoute route,
  Map<String, Object?> args,
) {
  if (route is SettingsToolRoute && route.toolName == kMcpManageToolName) {
    return args;
  }
  if (route is BridgeToolRoute) {
    final target = parseMcpBridgeArgs(args);
    if (target != null &&
        target.isCall &&
        target.serverName == kSettingsServerName &&
        target.toolName == kMcpManageToolName) {
      return target.arguments;
    }
  }
  return null;
}

Future<McpApprovalCheck> prepareMcpApproval(
  Ref ref,
  ToolRoute route,
  Map<String, Object?> args, {
  McpTaskContext? task,
}) async {
  final inner = mcpManagementArgs(route, args);
  if (inner != null) return captureMcpApprovalSnapshot(ref, inner, task: task);
  if (route
      case RemoteToolRoute(:final server) || StdioToolRoute(:final server)) {
    return (
      snapshot: McpApprovalSnapshot.external(server, route.toolName),
      error: null,
    );
  }
  if (route is BridgeToolRoute) {
    final target = parseMcpBridgeArgs(args);
    if (target != null &&
        target.isCall &&
        builtinToolRouteOf(target.serverName, target.toolName ?? '') == null) {
      try {
        final matches = (await ref.read(
          mcpServersProvider.future,
        )).where((s) => s.name == target.serverName);
        if (matches.length == 1 &&
            matches.single.isExternal &&
            matches.single.isActive &&
            target.toolName != null &&
            !(matches.single.disabledTools?.contains(target.toolName) ??
                false)) {
          return (
            snapshot: McpApprovalSnapshot.external(
              matches.single,
              target.toolName!,
            ),
            error: null,
          );
        }
      } on Object {
        return (snapshot: null, error: kMcpApprovalConflict);
      }
      return (snapshot: null, error: kMcpApprovalConflict);
    }
  }
  return (snapshot: null, error: null);
}

String approvalGraceKey(
  ToolRoute route,
  String toolName,
  Map<String, Object?> args, {
  McpApprovalSnapshot? snapshot,
}) {
  if (snapshot?.externalTool != null) return snapshot!.scopeKey;
  final inner = mcpManagementArgs(route, args);
  if (inner != null) return snapshot?.scopeKey ?? mcpManageScopeKey(inner);
  if (route is BridgeToolRoute) {
    final target = parseMcpBridgeArgs(args);
    if (target == null) return toolName;
    if (target.isCall) {
      return '$toolName::${Uri.encodeComponent(target.serverName ?? '')}::'
          '${Uri.encodeComponent(target.toolName ?? '')}';
    }
    return '$toolName::${target.action}';
  }
  return toolName;
}

/// Bridge 内层调用按真实目标判定，与直接调用保持一致：内层写操作（如
/// `manage_mcp add`）不能因为外层是 `mcp_bridge` 就绕过审批。
bool _bridgeCallNeedsConfirmation(
  Map<String, Object?> args, {
  required List<Workspace> workspaces,
}) {
  final target = parseMcpBridgeArgs(args);
  if (target == null || target.isReadOnly) return false;
  if (!target.isCall) return true;
  final inner = builtinToolRouteOf(target.serverName, target.toolName ?? '');
  // 外部服务器：副作用无法静态判定，保守走审批。
  if (inner == null) return true;
  return toolNeedsConfirmation(
    inner,
    inner.toolName,
    target.arguments,
    workspaces: workspaces,
  );
}

/// Whether the user's tool authorization whitelist ([policy], 工作区管理页
/// → 工具授权) lets this normally-gated call skip the confirmation prompt.
/// 高危终端命令（提权/换根、黑名单、递归强删）不受白名单覆盖，
/// 仍强制审批。
bool toolAutoApprovedByPolicy(
  ToolAuthPolicy policy,
  ToolRoute route,
  String toolName,
  Map<String, Object?> args, {
  List<Workspace> workspaces = const [],
}) {
  final String server;
  if (route is FileEditorToolRoute) {
    server = kFileEditorServerName;
  } else if (route is TerminalToolRoute) {
    server = kTerminalServerName;
  } else {
    return false;
  }
  if (!policy.isAutoApproved(server, toolName)) return false;
  return !(route is TerminalToolRoute &&
      terminalCommandIsHighRisk(toolName, args));
}

/// Whether this tool call is a command that can be aborted mid-flight
/// through the tool block's 中断 button (`terminal_execute` sends Ctrl-C to
/// the session), so the caller registers a cancel signal before running it.
bool isCancelableCommandCall(ToolRoute route, String toolName) {
  return route is TerminalToolRoute && toolName == 'terminal_execute';
}

/// Human-readable summary for a confirmation dialog.
String toolConfirmSummary(
  String toolName,
  Map<String, Object?> args, {
  McpApprovalSnapshot? snapshot,
}) {
  if (snapshot != null) {
    if (snapshot.externalTool != null) {
      final s = snapshot.server;
      return redactMcpText(
        '调用外部 MCP「${s.name}」 · ${snapshot.externalTool}\n服务器 ID    ${s.id}',
      );
    }
    final inner = toolName == kMcpBridgeToolName
        ? parseMcpBridgeArgs(args)?.arguments ?? const <String, Object?>{}
        : args;
    final summary = mcpManageConfirmSummary(inner, snapshot: snapshot);
    return toolName == kMcpBridgeToolName ? '通过 MCP 桥接调用：$summary' : summary;
  }
  switch (toolName) {
    case 'create_provider':
      return '创建模型供应商「${args['name'] ?? '未命名'}」';
    case 'delete_provider':
      return '删除模型供应商（ID: ${args['id']})';
    case 'add_model':
      return '向供应商添加模型「${args['name'] ?? '未命名'}」';
    case 'delete_model':
      return '从供应商删除模型「${args['modelId'] ?? ''}」';
    // @aether/file-editor write tools.
    case 'write':
      return args['path'] != null
          ? '覆盖写入文件「${_pathTail(args['path'])}」的全部内容'
          : '在「${_pathTail(args['parent_path'])}」下新建文件「${args['name'] ?? ''}」';
    case 'move':
      return args['destination_path'] != null
          ? '移动「${_pathTail(args['path'] ?? args['source_path'])}」到「${_pathTail(args['destination_path'])}」'
          : '将「${_pathTail(args['path'])}」重命名为「${args['new_name'] ?? ''}」';
    case 'delete_file':
      return '删除「${_pathTail(args['path'])}」';
    case 'edit':
      return '在「${_pathTail(args['path'])}」中替换「${args['search'] ?? ''}」';
    case 'terminal_execute':
      return '在工作区执行命令：${args['command'] ?? ''}';
    // @aether/browser 交互工具（升级设计 §2.2 M4b）。
    case 'browser_click':
      return '在内置浏览器中点击元素「${args['target'] ?? ''}」';
    case 'browser_input':
      return '向内置浏览器元素「${args['target'] ?? ''}」输入文本'
          '${args['submit'] == true ? '并提交' : ''}';
    case 'browser_select':
      return '在内置浏览器下拉框「${args['target'] ?? ''}」中选择'
          '「${args['value'] ?? ''}」';
    case 'browser_run':
      return '在内置浏览器页面执行批量脚本（多步交互）';
    // 只有 action=write 会走到确认（见 terminalToolNeedsConfirmation）。
    case 'terminal_session':
      return '向终端会话 ${args['session_id'] ?? ''} 的进程输入：${args['input'] ?? ''}';
    // @aether/knowledge 写操作（kb_manage）。
    case 'kb_manage':
      return _knowledgeManageSummary(args);
    // MCP 服务器管理（manage_mcp，list 外均需确认）。
    case kMcpManageToolName:
      return mcpManageConfirmSummary(args);
    // 技能库管理（skill_manage，list 外均需确认）。
    case kSkillManageToolName:
      return skillManageConfirmSummary(args);
    // 桥梁模式：摘要必须说清内层真实目标，否则用户无法判断批的是什么。
    case kMcpBridgeToolName:
      return _bridgeConfirmSummary(args);
    default:
      return '执行操作: $toolName';
  }
}

/// Bridge 审批摘要：内层为内置工具时复用其摘要，外层只作前缀。
String _bridgeConfirmSummary(Map<String, Object?> args) {
  final target = parseMcpBridgeArgs(args);
  if (target == null) return '通过 MCP 桥接执行操作';
  if (target.isReadOnly) return '通过 MCP 桥接查看服务器与工具';
  final inner = builtinToolRouteOf(target.serverName, target.toolName ?? '');
  if (inner != null) {
    return '通过 MCP 桥接调用「${target.serverName}」：'
        '${toolConfirmSummary(inner.toolName, target.arguments)}';
  }
  return '通过 MCP 桥接调用外部服务器「${target.serverName ?? '未知'}」'
      '的工具「${target.toolName ?? '未知'}」';
}

/// Confirmation summary for a `kb_manage` call, keyed by its `action`.
String _knowledgeManageSummary(Map<String, Object?> args) {
  final action = (args['action'] as String?)?.toLowerCase();
  switch (action) {
    case 'create':
      return '创建知识库「${args['name'] ?? '未命名'}」';
    case 'add_note':
      final title = (args['title'] as String?)?.trim();
      return '向知识库添加笔记${title == null || title.isEmpty ? '' : '「$title」'}';
    case 'add_url':
      return '抓取网页并摄取进知识库（${args['url'] ?? ''}）';
    case 'add_workspace':
      return '把工作区目录摄取进知识库（工作区 ID: ${args['workspace_id'] ?? ''}）';
    case 'retry_embeddings':
      return '补嵌知识库中嵌入失败的切块（ID: ${args['base_id'] ?? ''}）';
    case 'delete':
      return '删除知识库（ID: ${args['base_id'] ?? ''}）';
    case 'refresh':
      return '重建知识库索引（ID: ${args['base_id'] ?? ''}）';
    default:
      return '管理知识库: ${action ?? '未知操作'}';
  }
}

/// A short, human-readable tail for an opaque SAF `content://` path, used in
/// confirmation summaries. Falls back to the raw value when it can't decode.
String _pathTail(Object? path) {
  if (path == null) return '?';
  final raw = path.toString();
  if (raw.isEmpty) return '?';
  try {
    final decoded = Uri.decodeComponent(raw);
    final normalized = decoded.replaceAll('\\', '/');
    final segments = normalized
        .split('/')
        .where((s) => s.trim().isNotEmpty)
        .toList();
    if (segments.isEmpty) return raw;
    var tail = segments.last;
    final colon = tail.lastIndexOf(':');
    if (colon >= 0 && colon < tail.length - 1) tail = tail.substring(colon + 1);
    return tail;
  } catch (_) {
    return raw;
  }
}
