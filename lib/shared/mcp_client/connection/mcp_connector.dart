import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_exceptions.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_client.dart';

/// Opens connections for one family of transports. `McpConnectionManager`
/// holds a list of these and picks the first that [supports] a server —
/// supporting a new transport means adding a connector, not touching callers.
abstract interface class McpConnector {
  bool supports(McpServer server);

  /// Whether an enabled server is connected as soon as it is enabled, rather
  /// than on first use — true for local processes, which the user expects to
  /// see running (and failing visibly) the moment they switch them on.
  bool get connectsEagerly;

  /// Opens a connection to [server] and completes the MCP handshake. On
  /// failure nothing is left running. [onLog] receives the server's
  /// diagnostic output (stdio stderr), when the transport has any.
  Future<McpClient> connect(
    McpServer server, {
    required void Function(String line) onLog,
  });
}

/// 临时验证被取消时，握手尚未返回，连接池此时还拿不到可关闭的客户端。
abstract interface class CancellableMcpConnector implements McpConnector {
  @override
  Future<McpClient> connect(
    McpServer server, {
    required void Function(String line) onLog,
    Future<void>? cancelSignal,
  });
}

/// Completes the handshake on a freshly built [client], closing it if the
/// handshake fails so no socket / process leaks.
Future<McpClient> connectOrClose(
  McpClient client, {
  Future<void>? cancelSignal,
}) async {
  try {
    await Future.any<void>([
      client.connect(),
      if (cancelSignal != null)
        cancelSignal.then<void>((_) => throw const McpCancelledException()),
    ]);
  } on Object {
    await client.close();
    rethrow;
  }
  return client;
}
