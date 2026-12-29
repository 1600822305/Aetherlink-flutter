import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';
import 'package:aetherlink_flutter/shared/mcp_client/connection/mcp_connector.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_client.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_exceptions.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_server_kind.dart';
import 'package:aetherlink_flutter/shared/mcp_client/process/mcp_process.dart';
import 'package:aetherlink_flutter/shared/mcp_client/transport/stdio_transport.dart';

/// Connects to stdio servers: asks the [launchers] in order for one able to
/// start the server's process（工作区后端 / 桌面端本机），then speaks
/// JSON-RPC over its stdio.
class StdioMcpConnector implements CancellableMcpConnector {
  const StdioMcpConnector({required List<McpProcessLauncher> launchers})
    : _launchers = launchers;

  final List<McpProcessLauncher> _launchers;

  @override
  bool supports(McpServer server) => server.isStdio;

  @override
  bool get connectsEagerly => true;

  @override
  Future<McpClient> connect(
    McpServer server, {
    required void Function(String line) onLog,
    Future<void>? cancelSignal,
  }) async {
    final command = server.command?.trim();
    if (command == null || command.isEmpty) {
      throw const McpTransportException('stdio MCP 服务器缺少启动命令');
    }
    final launcher = _launchers.where((l) => l.canLaunch(server)).firstOrNull;
    if (launcher == null) {
      throw const McpTransportException('stdio MCP 服务器未选择运行环境（工作区）');
    }
    final process = await launcher.launch(server);
    return connectOrClose(
      McpClient(
        transport: StdioMcpTransport(process, onLog: onLog),
        requestTimeout: server.requestTimeout,
      ),
      cancelSignal: cancelSignal,
    );
  }
}
