import 'dart:convert';

/// Merges [headers] with the negotiated MCP protocol-version header (absent
/// until `initialize` completes). Caller-supplied values win.
Map<String, String> withMcpProtocolVersion(
  Map<String, String>? headers,
  String? protocolVersion,
) => {
  if (protocolVersion != null) 'mcp-protocol-version': protocolVersion,
  ...?headers,
};

/// Decodes one HTTP/SSE payload into JSON-RPC messages: a single object, or a
/// batch array. Blank payloads yield nothing; malformed JSON throws
/// [FormatException].
List<Map<String, Object?>> decodeJsonRpcPayload(String data) {
  final trimmed = data.trim();
  if (trimmed.isEmpty) return const [];
  final decoded = jsonDecode(trimmed);
  if (decoded is Map<String, dynamic>) return [decoded];
  if (decoded is List) return decoded.whereType<Map<String, dynamic>>().toList();
  return const [];
}
