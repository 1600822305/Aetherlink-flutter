/// The latest MCP protocol version this client supports, offered in the
/// `initialize` request body; the server may negotiate down.
const String kMcpProtocolVersion = '2025-06-18';

/// A bidirectional channel that carries JSON-RPC messages to and from one MCP
/// server — the Dart port of the SDK `Transport` interface
/// (`@modelcontextprotocol/sdk/shared/transport`). `McpClient` sits on top and
/// handles request/response correlation; a transport only moves raw messages.
///
/// Implementations, picked per `McpServerType` by the connectors:
///   * `StreamableHttpTransport` — the current spec (single endpoint, POST per
///     message; each POST's reply is JSON or an SSE stream).
///   * `SseClientTransport` — the legacy HTTP+SSE transport (a long-lived GET
///     stream for server→client, a POST endpoint announced by an `endpoint`
///     event for client→server).
///   * `StdioMcpTransport` — newline-delimited JSON over a child process.
abstract class McpTransport {
  /// Inbound JSON-RPC messages (responses + server-initiated requests and
  /// notifications). Broadcast so a single late listener never drops the reply
  /// that arrives during the same microtask as the send. The stream closing
  /// means the channel is gone for good; an error event carries the reason.
  Stream<Map<String, Object?>> get messages;

  /// Opens the channel.
  Future<void> start();

  /// Sends one JSON-RPC [message] (request, response or notification).
  Future<void> send(Map<String, Object?> message);

  /// Records the protocol version negotiated during `initialize`. Per spec,
  /// the `MCP-Protocol-Version` header carries the **negotiated** version and
  /// is only sent on requests **after** initialization — sending it up front
  /// makes strict servers reject the handshake with HTTP 400
  /// “Invalid MCP-Protocol-Version”. A no-op for header-less transports.
  void setProtocolVersion(String version);

  /// Tears down the channel and releases its resources.
  Future<void> close();
}
