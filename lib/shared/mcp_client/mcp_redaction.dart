// MCP 敏感信息脱敏。
//
// 执行阶段始终使用原始参数；审批卡、工具结果、日志、历史记录与模型重放
// 共用这里的同一套安全视图，避免凭据在任一路径以明文出现（管理工具重构
// 方案 §6.2）。判断不出是否敏感时只保留安全字段，不猜测、不回显原文。

import 'dart:convert';

import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';

/// 进程可能直接打印环境变量值，不能仅凭日志行中的字段名判断。
String redactMcpDiagnostic(McpServer server, String text) {
  final raw = server.args ?? const <String>[];
  final safe = redactMcpCommandArgs(raw)!;
  final secrets = <String>{
    ...?server.headers?.values,
    ...?server.env?.values,
    for (var i = 0; i < raw.length; i++)
      if (raw[i] != safe[i]) raw[i].substring(raw[i].indexOf('=') + 1),
    if (server.baseUrl case final url?)
      ...?Uri.tryParse(url)?.queryParameters.values,
  }..removeWhere((s) => s.isEmpty);
  var result = text;
  if (text.trimLeft().startsWith('{')) {
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map) result = jsonEncode(redactMcpArguments(decoded));
    } on FormatException {
      if (_sensitiveLogField.hasMatch(text)) return kMcpRedacted;
    }
  }
  for (final value
      in secrets.toList()..sort((a, b) => b.length.compareTo(a.length))) {
    result = result.replaceAll(value, kMcpRedacted);
  }
  return redactMcpText(
    result,
  ).replaceAllMapped(_logHeader, (m) => '${m.group(1)}$kMcpRedacted');
}

final _logHeader = RegExp(
  r'\b((?:authorization|cookie|api[-_]?key|password|secret|token)\s*:\s*)[^\r\n]+',
  caseSensitive: false,
);
final _sensitiveLogField = RegExp(
  r'"(?:env|headers|args|arguments|config)"\s*:',
  caseSensitive: false,
);

/// 敏感值统一替换成的占位符。
const String kMcpRedacted = '***';

/// 键名是否可能承载凭据。用于 headers / env / 任意工具参数与 URL 查询参数。
///
/// 用词边界而非子串匹配：`author`、`monkey` 这类普通键不能被误判；camelCase
/// 键先拆成下划线形式再判定，否则 `accessToken` 会被漏掉。
bool isSensitiveMcpKey(String key) =>
    _sensitiveKey.hasMatch(key) ||
    _sensitiveKey.hasMatch(
      key.replaceAllMapped(
        RegExp('([a-z0-9])([A-Z])'),
        (m) => '${m.group(1)}_${m.group(2)}',
      ),
    );

final RegExp _sensitiveKey = RegExp(
  r'(^|[^a-z0-9])'
  r'(token|secret|password|passwd|pwd|api[-_]?key|apikey|authorization|'
  r'credentials?|cookie|private[-_]?key|access[-_]?key|session[-_]?key|'
  r'client[-_]?secret|refresh[-_]?token)'
  r'([^a-z0-9]|$)',
  caseSensitive: false,
);

final RegExp _urlUserInfo = RegExp(r'([a-zA-Z][a-zA-Z0-9+.\-]*://)([^/@\s]+)@');

final RegExp _queryPair = RegExp(r'([?&])([^=&\s]+)=([^&\s]*)');

final RegExp _bearer = RegExp(r'(bearer\s+)[^\s,;)]+', caseSensitive: false);

final RegExp _keyValue = RegExp(r'([A-Za-z0-9_.\-]+)(\s*=\s*)([^\s,;]+)');

/// 常见凭据前缀（GitHub / OpenAI / Slack / AWS）。命中即整体隐藏。
final RegExp _knownToken = RegExp(
  r'\b(ghp|gho|ghu|ghs|ghr|github_pat|sk|xoxb|xoxp|AKIA|ASIA)[-_][A-Za-z0-9_\-]{8,}',
);

/// 隐藏 URL 里的用户信息与敏感查询参数值。
String redactMcpUrl(String url) {
  var out = url.replaceAllMapped(
    _urlUserInfo,
    (m) => '${m.group(1)}$kMcpRedacted@',
  );
  return _redactQuery(out);
}

/// 文本（原始异常、日志行、错误消息）脱敏。
String redactMcpText(String text) {
  var out = text.replaceAllMapped(_bearer, (m) => '${m.group(1)}$kMcpRedacted');
  out = out.replaceAllMapped(
    _urlUserInfo,
    (m) => '${m.group(1)}$kMcpRedacted@',
  );
  out = _redactQuery(out);
  out = out.replaceAllMapped(_keyValue, (m) {
    final key = m.group(1)!;
    if (!isSensitiveMcpKey(key)) return m.group(0)!;
    return '$key${m.group(2)}$kMcpRedacted';
  });
  return out.replaceAll(_knownToken, kMcpRedacted);
}

String _redactQuery(String input) => input.replaceAllMapped(_queryPair, (m) {
  final key = m.group(2)!;
  if (!isSensitiveMcpKey(_safeDecode(key))) return m.group(0)!;
  return '${m.group(1)}$key=$kMcpRedacted';
});

/// 请求头 / 环境变量：只保留键名，值一律隐藏（审批卡与结果同款）。
Map<String, String>? redactMcpSecretMap(Map<Object?, Object?>? map) {
  if (map == null) return null;
  return {for (final key in map.keys) key.toString(): kMcpRedacted};
}

/// 命令行参数：隐藏 `--token=xxx`、敏感开关的下一个值与参数里的 URL 凭据。
List<String>? redactMcpCommandArgs(List<String>? args) =>
    args == null ? null : _safeCommandArgs(args).cast<String>();

List<Object?> _safeCommandArgs(List<Object?> args) {
  final out = <Object?>[];
  var hideNext = false;
  for (final arg in args) {
    if (hideNext) {
      out.add(kMcpRedacted);
      hideNext = false;
      continue;
    }
    if (arg is! String) {
      out.add(_safeField('', arg));
      continue;
    }
    final option = _commandOption.firstMatch(arg);
    final flag = option?.group(1);
    if (flag != null &&
        (isSensitiveMcpKey(flag) || _privateFlags.contains(flag))) {
      hideNext = arg.trim() == flag;
      out.add(hideNext ? flag : '$flag=$kMcpRedacted');
      continue;
    }
    out.add(redactMcpText(arg));
  }
  return out;
}

final _commandOption = RegExp(r'^\s*(-[^=:\s]+)');
const _privateFlags = {'--header', '-H', '--env', '--auth'};

/// 递归处理 Bridge 的 arguments 和管理请求的 config，原始参数只用于执行。
Map<String, Object?> redactMcpArguments(Map<Object?, Object?> args) => {
  for (final entry in args.entries)
    entry.key.toString(): _safeField(entry.key.toString(), entry.value),
};

Object? _safeField(String key, Object? value) {
  if (value == null) return null;
  if (isSensitiveMcpKey(key)) return kMcpRedacted;
  switch (key.toLowerCase()) {
    case 'env':
    case 'headers':
      // 自定义字段名不能用来判断值是否安全。
      return value is Map ? redactMcpSecretMap(value) : kMcpRedacted;
    case 'args':
      if (value is List) return _safeCommandArgs(value);
      if (value is String) return kMcpRedacted;
    case 'config':
    case 'arguments':
      if (value is String) return kMcpRedacted;
  }
  if (value is Map) return redactMcpArguments(value);
  if (value is List) return [for (final item in value) _safeField('', item)];
  if (value is String) return redactMcpText(value);
  return value;
}

/// 工具参数 JSON 的安全视图（落库 / 重放 / 展示共用）。
///
/// 完整 JSON 按键脱敏；未闭合的流式片段按工具区分：
///   * MCP 管理/发现类工具（[kPlaceholderStreamingTools]）的未闭合片段只给占位符，
///     因为分片里的 headers / env 无法可靠判定；
///   * 其余工具保留结构与安全字段（path / content / command / result），只隐藏
///     敏感键的值与文本里的凭据模式，实时预览不退化。
String safeToolArgsText(String raw, {String? toolName}) {
  if (raw.isEmpty) return raw;
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map) {
      return jsonEncode(redactMcpArguments(decoded));
    }
  } on FormatException {
    // 未闭合片段：走下面的分支。
  }
  if (toolName != null && kPlaceholderStreamingTools.contains(toolName)) {
    return kStreamingArgsPlaceholder;
  }
  return redactMcpPartialJson(raw);
}

/// 未闭合片段里一律给占位符的工具：参数含服务器配置与凭据，分片不可靠。
const Set<String> kPlaceholderStreamingTools = {
  'manage_mcp',
  'mcp_bridge',
  'load_mcp_tools',
};

/// 未闭合参数片段的占位内容。字段名不与真实参数同名，UI 不会当成已定稿。
const String kStreamingArgsPlaceholder = '{"__streaming__":true}';

/// 未闭合 JSON 片段的脱敏：敏感键的值整体隐藏，其余文本做凭据模式脱敏。
///
/// 键、括号与数组结构保持不变，UI 的流式预览（`path` / `content` /
/// `command` / `result`）仍能按字段取值。
String redactMcpPartialJson(String raw) {
  final masked = raw.replaceAllMapped(_partialField, (m) {
    // 值为对象/数组时不替换（保留结构），其内部敏感键由后续扫描继续隐藏。
    final value = m.group(3);
    if (value == null) return m.group(0)!;
    final key = _unquote(m.group(1)!);
    if (!isSensitiveMcpKey(key)) return m.group(0)!;
    return '${m.group(1)}${m.group(2)}"$kMcpRedacted"';
  });
  return redactMcpText(masked);
}

final RegExp _partialField = RegExp(
  r'("(?:[^"\\]|\\.)*")(\s*:\s*)'
  r'("(?:[^"\\]|\\.)*"?|[^,}\]\s{][^,}\]]*)?',
);

String _unquote(String raw) {
  if (raw.length < 2) return raw;
  final inner = raw.substring(1, raw.length - 1);
  return inner.replaceAll(r'\"', '"').replaceAll(r'\\', r'\');
}

String redactMcpArgumentsJson(String raw) => safeToolArgsText(raw);

String _safeDecode(String raw) {
  try {
    return Uri.decodeComponent(raw);
  } on FormatException {
    return raw;
  }
}
