import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';

/// A long-lived child process hosting a stdio MCP server: stdin / stdout /
/// stderr 三路分离、无回显无 CR/LF 翻译（PTY 会破坏 JSON-RPC 的按行分帧）。
abstract class McpProcess {
  /// The process's raw stdout bytes.
  Stream<List<int>> get stdout;

  /// The process's raw stderr bytes (launch/runtime logs live here).
  Stream<List<int>> get stderr;

  /// Sends [data] to the process's stdin.
  void write(List<int> data);

  /// Completes when the process exits or the channel to it drops.
  Future<void> get done;

  /// The exit status once [done] completes, or null when unknown.
  int? get exitCode;

  /// Kills the process and releases the channel.
  Future<void> close();
}

/// Starts the process for a stdio server in one kind of environment（本机、
/// 工作区后端…）。`StdioMcpConnector` 按顺序问每个 launcher，第一个
/// [canLaunch] 的负责拉起。
abstract interface class McpProcessLauncher {
  bool canLaunch(McpServer server);

  Future<McpProcess> launch(McpServer server);
}
