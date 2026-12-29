import 'package:aetherlink_flutter/shared/domain/mcp_tool.dart';

/// The synthetic tool name the model calls to drive MCP servers dynamically —
/// the port of the web `MCP_BRIDGE_TOOL_NAME` (`McpBridgeTool.ts`).
const String kMcpBridgeToolName = 'mcp_bridge';

/// Virtual server marker for the bridge tool: it belongs to no real MCP server,
/// so dispatch routes it in-process. Matches the web `'__bridge__'`.
const String kBridgeVirtualServer = '__bridge__';

/// `mcp_bridge` 的内层目标。审批判定与执行前检查都要按真实目标（服务器 +
/// 工具 + 参数）进行，不能只看外层工具名（管理工具重构方案 §6.1）。
class McpBridgeTarget {
  const McpBridgeTarget({
    required this.action,
    this.serverName,
    this.toolName,
    this.arguments = const <String, Object?>{},
  });

  final String action;
  final String? serverName;
  final String? toolName;
  final Map<String, Object?> arguments;

  bool get isCall => action == 'call';

  /// 只读操作：列服务器 / 列工具，不改配置也不执行外部副作用。
  bool get isReadOnly => action == 'list_servers' || action == 'list_tools';
}

/// 解析 `mcp_bridge` 参数；action 缺失或非法时返回 null。
McpBridgeTarget? parseMcpBridgeArgs(Map<String, Object?> args) {
  String? field(String key) {
    final value = args[key];
    return value is String ? value.trim() : null;
  }

  final action = field('action');
  if (action == null || action.isEmpty) return null;
  final rawArguments = args['arguments'];
  if (action == 'call' && rawArguments != null && rawArguments is! Map) {
    return null;
  }
  return McpBridgeTarget(
    action: action,
    serverName: field('server'),
    toolName: field('tool'),
    arguments: rawArguments is Map
        ? rawArguments.map((k, v) => MapEntry(k.toString(), v))
        : const <String, Object?>{},
  );
}

/// The `mcp_bridge` tool definition — the port of `MCP_BRIDGE_TOOL_DEFINITION`.
/// When bridge mode is on, this single tool replaces injecting every server's
/// tools: the model discovers servers/tools and calls them on demand via the
/// `action` argument (`list_servers` / `list_tools` / `call`).
const McpToolDefinition kMcpBridgeToolDefinition = McpToolDefinition(
  name: kMcpBridgeToolName,
  description:
      '动态调用 MCP 工具服务器。支持三种操作：list_servers（列出所有可用服务器）、'
      'list_tools（列出某服务器的工具，需 server）、call（调用工具，需 server、tool、arguments）。',
  inputSchema: {
    'type': 'object',
    'properties': {
      'action': {
        'type': 'string',
        'enum': ['list_servers', 'list_tools', 'call'],
        'description': '操作类型',
      },
      'server': {'type': 'string', 'description': '服务器名称（call 必须使用唯一完整名称）'},
      'tool': {'type': 'string', 'description': '工具名称（call 时必填）'},
      'arguments': {
        'type': 'object',
        'description': '工具参数（call 时传入）',
        'additionalProperties': true,
      },
    },
    'required': ['action'],
  },
);
