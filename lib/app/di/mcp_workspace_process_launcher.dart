import 'package:aetherlink_flutter/features/workspace/domain/workspace_backend.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_exceptions.dart';
import 'package:aetherlink_flutter/shared/mcp_client/process/command_line.dart';
import 'package:aetherlink_flutter/shared/mcp_client/process/mcp_process.dart';

/// 经 `McpServer.workspaceId` 指定的工作区后端（proot 容器 / SSH）拉起进程。
/// 移动端不能直接执行任意二进制，stdio server 只能跑在这类终端环境里。
///
/// 放在组合根而不是 `shared/mcp_client`：它是 MCP 客户端与 workspace
/// feature 之间的适配器，`shared` 不能依赖 feature。
class WorkspaceMcpProcessLauncher implements McpProcessLauncher {
  const WorkspaceMcpProcessLauncher(this._resolveBackend);

  final Future<WorkspaceBackend> Function(String workspaceId) _resolveBackend;

  @override
  bool canLaunch(McpServer server) =>
      server.workspaceId?.trim().isNotEmpty ?? false;

  @override
  Future<McpProcess> launch(McpServer server) async {
    final backend = await _resolveBackend(server.workspaceId!.trim());
    if (!backend.capabilities.canExec) {
      throw const McpTransportException('所选工作区后端不支持执行命令（如 SAF）');
    }
    final cwd = server.cwd?.trim();
    final session = await backend.startProcess(
      buildPosixCommandLine(server.command!.trim(), server.args ?? const []),
      workingDirectory: (cwd?.isNotEmpty ?? false) ? cwd : null,
      environment: server.env,
    );
    return _WorkspaceMcpProcess(session);
  }
}

class _WorkspaceMcpProcess implements McpProcess {
  const _WorkspaceMcpProcess(this._session);

  final WorkspaceProcessSession _session;

  @override
  Stream<List<int>> get stdout => _session.stdout;

  @override
  Stream<List<int>> get stderr => _session.stderr;

  @override
  void write(List<int> data) => _session.write(data);

  @override
  Future<void> get done => _session.done;

  @override
  int? get exitCode => _session.exitCode;

  @override
  Future<void> close() => _session.close();
}
