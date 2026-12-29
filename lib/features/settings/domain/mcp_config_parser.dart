import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';

/// 解析 `mcpServers` 条目得到的连接配置字段（不含 id / isActive / 关联
/// 关系）。设置表单、JSON 导入与管理工具共用这一份解析，避免三处各写一套
/// 类型推断。
class McpParsedConfig {
  const McpParsedConfig({
    required this.type,
    this.baseUrl,
    this.headers,
    this.command,
    this.args,
    this.env,
    this.cwd,
    this.timeout,
    this.description,
  });

  final McpServerType type;
  final String? baseUrl;
  final Map<String, String>? headers;
  final String? command;
  final List<String>? args;
  final Map<String, String>? env;
  final String? cwd;
  final int? timeout;
  final String? description;
}

/// 显式类型别名 → 枚举；无法识别返回 null，由校验层报错而不是静默回退
///（未知类型必须让用户改配置，不能猜）。
McpServerType? mcpServerTypeFromAlias(String raw) {
  final normalized = raw.toLowerCase().replaceAll(RegExp('[-_]'), '');
  return switch (normalized) {
    'streamablehttp' || 'streamable' => McpServerType.streamableHttp,
    // 旧配置里的 httpStream 走 HTTP+SSE，语义等同 sse。
    'httpstream' => McpServerType.httpStream,
    'inmemory' || 'memory' => McpServerType.inMemory,
    'sse' || 'serversent' || 'serversentevents' => McpServerType.sse,
    'stdio' || 'standardio' => McpServerType.stdio,
    _ => null,
  };
}

/// 缺省类型推断：`command` → stdio，`url` / `baseUrl` → sse；同时出现两者
/// 视为冲突，返回 null 交给校验层报错。需要 Streamable HTTP 时必须显式指定。
McpServerType? inferMcpServerType(Map<String, Object?> config) {
  final hasCommand = config['command'] != null;
  final hasUrl = config['url'] != null || config['baseUrl'] != null;
  if (hasCommand && hasUrl) return null;
  if (hasCommand) return McpServerType.stdio;
  if (hasUrl) return McpServerType.sse;
  return null;
}

/// 解析一个条目。类型字段非法或无法推断时返回 null（原因由校验层给出）。
McpParsedConfig? parseMcpConfig(Map<String, Object?> config) {
  final rawType = config['type'];
  McpServerType? type;
  if (rawType != null) {
    if (rawType is! String) return null;
    type = mcpServerTypeFromAlias(rawType);
    if (type == null) return null;
  } else {
    type = inferMcpServerType(config);
    if (type == null) return null;
  }

  final rawUrl = config['url'] ?? config['baseUrl'];
  final rawTimeout = config['timeout'];
  return McpParsedConfig(
    type: type,
    baseUrl: rawUrl is String ? rawUrl.trim() : null,
    headers: stringMap(config['headers']),
    command: config['command'] is String
        ? (config['command'] as String).trim()
        : null,
    args: stringList(config['args']),
    env: stringMap(config['env']),
    cwd: config['cwd'] is String ? (config['cwd'] as String).trim() : null,
    timeout: rawTimeout is int
        ? rawTimeout
        : (rawTimeout is String ? int.tryParse(rawTimeout.trim()) : null),
    description: config['description'] is String
        ? config['description'] as String
        : null,
  );
}

/// 宽松的字符串映射：非 Map 返回 null（由校验层按字段报错），值统一转成
/// 字符串，兼容导入里写成数字/布尔的环境变量。
Map<String, String>? stringMap(Object? value) {
  if (value is! Map) return null;
  return value.map((k, v) => MapEntry(k.toString(), v?.toString() ?? ''));
}

/// 宽松的字符串列表：非 List 返回 null。
List<String>? stringList(Object? value) {
  if (value is! List) return null;
  return value.map((e) => e.toString()).toList();
}
