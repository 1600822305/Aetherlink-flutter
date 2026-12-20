/// Thrown when a transport cannot reach or talk to the server (network failure,
/// non-2xx HTTP status, missing SSE endpoint, child process gone). The
/// connection is considered dead: [McpConnectionManager] evicts it so the next
/// call reconnects.
class McpTransportException implements Exception {
  const McpTransportException(this.message);

  final String message;

  @override
  String toString() => 'McpTransportException: $message';
}

/// The server no longer recognises our `Mcp-Session-Id` (Streamable HTTP
/// answers 404). The request was rejected before running, so re-initialising
/// and retrying is always safe — unlike a generic transport failure.
class McpSessionExpiredException extends McpTransportException {
  const McpSessionExpiredException() : super('MCP 会话已过期');
}

/// The caller cancelled a request before the server answered. The connection
/// itself is still usable.
class McpCancelledException implements Exception {
  const McpCancelledException();

  @override
  String toString() => 'McpCancelledException: 调用已取消';
}

/// Thrown when an MCP server returns a JSON-RPC error, or a request times out.
/// The connection itself is still usable.
class McpRpcException implements Exception {
  const McpRpcException(this.message, {this.code});

  final String message;
  final int? code;

  @override
  String toString() => 'McpRpcException(${code ?? '-'}): $message';
}
