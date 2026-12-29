import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'package:aetherlink_flutter/shared/domain/mcp_tool.dart';

/// A tool discovered on an external server: the model-facing [definition] (with
/// a function-call-safe name) plus the original [toolName] used on the wire.
class McpDiscoveredTool {
  const McpDiscoveredTool({required this.toolName, required this.definition});

  final String toolName;
  final McpToolDefinition definition;

  McpDiscoveredTool withName(String name) => name == definition.name
      ? this
      : McpDiscoveredTool(
          toolName: toolName,
          definition: McpToolDefinition(
            name: name,
            description: definition.description,
            inputSchema: definition.inputSchema,
          ),
        );
}

/// 旧名称会折叠连续分隔符，双连字符因此不会占用任何未冲突的旧名称。
String disambiguateMcpToolName(
  String base,
  String serverId,
  String toolName, {
  int attempt = 0,
}) {
  final key = jsonEncode([serverId, toolName, if (attempt > 0) attempt]);
  final suffix = sha256.convert(utf8.encode(key)).toString().substring(0, 12);
  final prefix = base.length > 49 ? base.substring(0, 49) : base;
  return '${prefix.replaceFirst(RegExp(r'[_-]+$'), '')}--$suffix';
}

/// Port of the web `buildFunctionCallToolName`: derives a function-call-safe,
/// ≤63-char tool name from [serverName] + [toolName] so distinct servers don't
/// collide and providers (OpenAI requires `^[a-zA-Z0-9_-]+$`) accept it.
String buildFunctionCallToolName(String serverName, String toolName) {
  final sanitizedServer = serverName.trim().replaceAll('-', '_');
  final sanitizedTool = toolName.trim().replaceAll('-', '_');
  final serverSlice = sanitizedServer.length > 7
      ? sanitizedServer.substring(0, 7)
      : sanitizedServer;

  var name = sanitizedTool;
  if (!sanitizedTool.contains(serverSlice)) {
    name = '$serverSlice-$sanitizedTool';
  }

  name = name.replaceAll(RegExp('[^a-zA-Z0-9_-]'), '_');

  if (!RegExp('^[a-zA-Z]').hasMatch(name)) {
    name = 'tool-$name';
  }

  name = name.replaceAll(RegExp('[_-]{2,}'), '_');

  // Anthropic 把 `mcp_` 单下划线前缀视为伪装的 Claude Code MCP 工具名
  // （官方格式是 `mcp__server__tool` 双下划线），OAuth 通道会整个请求
  // 400，避开该前缀。
  if (name.startsWith('mcp_')) {
    name = 'ext_$name';
  }

  if (name.length > 63) {
    name = name.substring(0, 63);
  }

  if (name.endsWith('_') || name.endsWith('-')) {
    name = name.substring(0, name.length - 1);
  }

  return name;
}
