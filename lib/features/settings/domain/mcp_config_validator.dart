import 'package:aetherlink_flutter/features/settings/domain/mcp_config_parser.dart';
import 'package:aetherlink_flutter/shared/config/builtin_mcp_servers.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_server_kind.dart';

/// 一条校验失败：字段 + 可直接展示给用户的说明。
class McpConfigIssue {
  const McpConfigIssue(this.field, this.message);

  final String field;
  final String message;

  @override
  String toString() => message;
}

/// 配置校验结果。校验通过时 [server] 非空；失败时 [issues] 列出全部问题，
/// 一次返回，避免用户「改一个报一个」。
class McpConfigValidation {
  const McpConfigValidation({this.server, this.issues = const []});

  final McpServer? server;
  final List<McpConfigIssue> issues;

  bool get isValid => server != null && issues.isEmpty;

  String get summary => issues.map((issue) => issue.message).join('；');
}

/// 校验一个 `mcpServers` 条目并生成可保存的 [McpServer]。
///
/// [base] 存在时继承关联字段（禁用工具、工具权限覆盖、供应商、图标、标签、
/// 分类），用于 `update` 保留未指定字段；新写入时 [base] 为 null。
McpConfigValidation validateMcpServerConfig({
  required String id,
  required String name,
  required Map<String, Object?> config,
  McpServer? base,
  bool? isActive,
  String? workspaceId,
}) {
  final issues = <McpConfigIssue>[];
  final trimmedName = name.trim();
  if (trimmedName.isEmpty) {
    issues.add(const McpConfigIssue('name', '服务器名称不能为空'));
  } else if (isBuiltinMcpServerName(trimmedName)) {
    issues.add(McpConfigIssue('name', '「$trimmedName」是内置工具服务器名称，不能用作外部服务器名'));
  }

  if (config.isEmpty) {
    issues.add(const McpConfigIssue('config', 'config 不能为空'));
    return McpConfigValidation(issues: issues);
  }

  final parsed = parseMcpConfig(config);
  if (parsed == null) {
    final rawType = config['type'];
    if (rawType != null && rawType is String) {
      issues.add(
        McpConfigIssue(
          'type',
          '未知的服务器类型「$rawType」（可用：stdio/sse/streamableHttp）',
        ),
      );
    } else if (rawType != null) {
      issues.add(const McpConfigIssue('type', 'type 必须是字符串'));
    } else if (config['command'] != null &&
        (config['url'] != null || config['baseUrl'] != null)) {
      issues.add(
        const McpConfigIssue(
          'type',
          'command 与 url 不能同时出现：stdio 用 command，远程用 url；'
              '需要 Streamable HTTP 时显式写 type',
        ),
      );
    } else {
      issues.add(
        const McpConfigIssue('type', '无法推断类型：stdio 需要 command，远程需要 url'),
      );
    }
    return McpConfigValidation(issues: issues);
  }

  if (parsed.type == McpServerType.inMemory) {
    issues.add(const McpConfigIssue('type', 'inMemory 只用于内置工具服务器，不能通过配置写入'));
  }

  final hasCommand = config['command'] != null;
  final hasUrl = config['url'] != null || config['baseUrl'] != null;
  if (parsed.type == McpServerType.stdio && hasUrl) {
    issues.add(const McpConfigIssue('url', 'stdio 服务器不接受 url/baseUrl'));
  }
  if (parsed.type != McpServerType.stdio && hasCommand) {
    issues.add(const McpConfigIssue('command', '远程服务器不接受 command'));
  }

  if (parsed.type == McpServerType.stdio) {
    if (config['command'] is! String || (parsed.command ?? '').isEmpty) {
      issues.add(const McpConfigIssue('command', 'stdio 服务器需要非空 command'));
    }
  } else {
    final url = parsed.baseUrl ?? '';
    final uri = url.isEmpty ? null : Uri.tryParse(url);
    if (uri == null ||
        !uri.hasScheme ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      issues.add(const McpConfigIssue('url', '远程服务器需要有效的 HTTP(S) URL'));
    }
  }

  if (config['headers'] != null && parsed.headers == null) {
    issues.add(const McpConfigIssue('headers', 'headers 必须是字符串键值对象'));
  }
  if (config['env'] != null && parsed.env == null) {
    issues.add(const McpConfigIssue('env', 'env 必须是字符串键值对象'));
  }
  if (config['args'] != null && parsed.args == null) {
    issues.add(const McpConfigIssue('args', 'args 必须是字符串数组'));
  }
  if (config['cwd'] != null && config['cwd'] is! String) {
    issues.add(const McpConfigIssue('cwd', 'cwd 必须是字符串'));
  }
  if (config['timeout'] != null) {
    final timeout = parsed.timeout;
    if (timeout == null || timeout <= 0) {
      issues.add(const McpConfigIssue('timeout', 'timeout 必须是正整数秒'));
    }
  }

  if (issues.isNotEmpty) return McpConfigValidation(issues: issues);

  final server = McpServer(
    id: id,
    name: trimmedName,
    type: parsed.type,
    isActive: isActive ?? base?.isActive ?? false,
    description: parsed.description ?? base?.description,
    baseUrl: parsed.baseUrl,
    headers: parsed.headers,
    env: parsed.env,
    args: parsed.args,
    command: parsed.command,
    cwd: parsed.cwd,
    timeout: parsed.timeout,
    workspaceId: workspaceId ?? base?.workspaceId,
    disabledTools: base?.disabledTools,
    toolPermissionOverrides: base?.toolPermissionOverrides,
    provider: base?.provider,
    logoUrl: base?.logoUrl,
    tags: base?.tags,
    category: base?.category,
  );
  return McpConfigValidation(server: server);
}

/// 已保存服务器的可再校验视图（`mcpServers` 条目形状）。
Map<String, Object?> mcpConfigViewOf(McpServer server) => {
  'type': server.type.name,
  if (server.baseUrl != null) 'url': server.baseUrl,
  if (server.command != null) 'command': server.command,
  if (server.args != null) 'args': server.args,
  if (server.env != null) 'env': server.env,
  if (server.headers != null) 'headers': server.headers,
  if (server.cwd != null) 'cwd': server.cwd,
  if (server.timeout != null) 'timeout': server.timeout,
  if (server.description != null) 'description': server.description,
};

/// 局部合并 [patch] 到 [current]：
///   * 未出现的键保持原值；
///   * 显式 `null` 清除该字段；
///   * `headers` / `env` 按键合并，键值为 `null` 时删除该键；
///   * 数组整体替换。
///
/// 目标（URL / 命令 / 参数）变更且 patch 没有显式给出凭据字段时，清空旧
/// 凭据并置 [credentialsDropped]，避免把旧密钥自动发给新目标。
({Map<String, Object?> config, bool credentialsDropped}) mergeMcpConfigView(
  Map<String, Object?> current,
  Map<String, Object?> patch,
) {
  final next = Map<String, Object?>.of(current);
  for (final entry in patch.entries) {
    final key = entry.key == 'baseUrl' ? 'url' : entry.key;
    final value = entry.value;
    if (key == 'headers' || key == 'env') {
      if (value == null) {
        next[key] = null;
        continue;
      }
      if (value is! Map) {
        next[key] = value;
        continue;
      }
      final merged = Map<String, Object?>.from(
        (next[key] as Map?)?.map((k, v) => MapEntry(k.toString(), v)) ??
            const <String, Object?>{},
      );
      for (final item in value.entries) {
        if (item.value == null) {
          merged.remove(item.key.toString());
        } else {
          merged[item.key.toString()] = item.value;
        }
      }
      next[key] = merged.isEmpty ? null : merged;
      continue;
    }
    next[key] = value;
  }

  var credentialsDropped = false;
  final urlChanged = !_sameValue(current['url'], next['url']);
  final commandChanged = !_sameValue(current['command'], next['command']);
  final argsChanged = !_sameValue(current['args'], next['args']);
  // 目标变更时旧凭据整体不带入：patch 显式给出的 headers / env 视为新目标的
  // 全量凭据，不再与旧键合并——否则换了 URL 后旧 token 会被发给新目标。
  if (urlChanged) {
    final scoped = targetScopedSecret(patch['headers']);
    if (scoped == null && current['headers'] != null) credentialsDropped = true;
    next['headers'] = scoped;
  }
  if (commandChanged || argsChanged || current['cwd'] != next['cwd']) {
    final scoped = targetScopedSecret(patch['env']);
    if (scoped == null && current['env'] != null) credentialsDropped = true;
    next['env'] = scoped;
  }
  return (config: next, credentialsDropped: credentialsDropped);
}

/// 目标变更时 patch 提供的凭据：只取显式给出的键（`null` 值视为不提供），
/// 不与旧值合并。非 Map 原样返回，交给校验层报错。
Object? targetScopedSecret(Object? provided) {
  if (provided == null) return null;
  if (provided is! Map) return provided;
  final out = <String, Object?>{};
  for (final entry in provided.entries) {
    if (entry.value != null) out[entry.key.toString()] = entry.value;
  }
  return out.isEmpty ? null : out;
}

/// 运行环境是否变化（`update` 换工作区等同于换执行目标）。
bool mcpRunEnvironmentChanged(McpServer current, String? workspaceId) =>
    (workspaceId ?? '') != (current.workspaceId ?? '');

/// 查重只提示候选，不比较或公开凭据，也不自动合并不同账号。
bool mcpSameLaunchTarget(McpServer a, McpServer b) {
  if (a.isHttp && b.isHttp) {
    return (a.type == McpServerType.streamableHttp) ==
            (b.type == McpServerType.streamableHttp) &&
        Uri.tryParse(a.baseUrl ?? '') == Uri.tryParse(b.baseUrl ?? '');
  }
  return a.isStdio &&
      b.isStdio &&
      a.workspaceId == b.workspaceId &&
      a.command == b.command &&
      a.cwd == b.cwd &&
      _sameValue(a.args ?? const [], b.args ?? const []);
}

List<String> reusedMcpCredentialKeys(McpServer old, McpServer next) {
  if (!next.isExternal || mcpSameLaunchTarget(old, next)) return const [];
  final previous = next.isHttp ? old.headers : old.env;
  final current = next.isHttp ? next.headers : next.env;
  if (previous == null || current == null) return const [];
  return [
    for (final entry in current.entries)
      if (entry.value.isNotEmpty && previous.containsValue(entry.value))
        entry.key,
  ];
}

/// 合并后的配置是否仍指向同一台外部服务器（供执行前复核目标用）。
bool mcpServerTargetsSameConnection(McpServer a, McpServer b) =>
    a.type == b.type &&
    a.baseUrl == b.baseUrl &&
    a.command == b.command &&
    _sameValue(a.args, b.args) &&
    a.cwd == b.cwd &&
    a.workspaceId == b.workspaceId &&
    a.timeout == b.timeout &&
    a.isHttp == b.isHttp;

bool _sameValue(Object? a, Object? b) {
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
  return a == b;
}
