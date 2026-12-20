import 'dart:async';
import 'dart:io';

import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_exceptions.dart';
import 'package:aetherlink_flutter/shared/mcp_client/process/command_line.dart';
import 'package:aetherlink_flutter/shared/mcp_client/process/mcp_process.dart';

/// 桌面端直接在本机拉起进程，不需要工作区：未选运行环境
/// （`workspaceId` 为空）的 stdio server 由它负责。
class LocalMcpProcessLauncher implements McpProcessLauncher {
  const LocalMcpProcessLauncher({required this.isSupported});

  /// 宿主是否允许直接执行本机程序（桌面端 true，移动端 false）。
  final bool isSupported;

  @override
  bool canLaunch(McpServer server) =>
      isSupported && (server.workspaceId?.trim().isEmpty ?? true);

  @override
  Future<McpProcess> launch(McpServer server) async {
    final command = server.command!.trim();
    final args = server.args ?? const <String>[];
    final cwd = server.cwd?.trim();
    final workingDirectory = (cwd?.isNotEmpty ?? false) ? cwd : null;
    try {
      final Process process;
      if (Platform.isWindows) {
        // npx / uvx 在 Windows 上是 .cmd 包装，必须经 shell 才能解析。
        process = await Process.start(
          command,
          args,
          workingDirectory: workingDirectory,
          environment: server.env,
          runInShell: true,
        );
      } else {
        // 图形界面启动的应用拿不到用户 shell 的 PATH（nvm / homebrew 等），
        // 经登录 shell 拉起才能找到 node / uvx。
        process = await Process.start(
          Platform.environment['SHELL'] ?? '/bin/sh',
          ['-lc', 'exec ${buildPosixCommandLine(command, args)}'],
          workingDirectory: workingDirectory,
          environment: server.env,
        );
      }
      return _LocalMcpProcess(process);
    } on ProcessException catch (e) {
      throw McpTransportException('启动进程失败 · ${e.message}');
    }
  }
}

class _LocalMcpProcess implements McpProcess {
  _LocalMcpProcess(this._process) {
    done = _process.exitCode.then((code) {
      _exitCode = code;
    });
    // 进程退出瞬间仍在写 stdin 会得到 broken pipe；退出本身已由 [done]
    // 上报，这里的错误不能变成未处理异常。
    unawaited(_process.stdin.done.catchError((Object _) {}));
  }

  final Process _process;
  int? _exitCode;

  @override
  Stream<List<int>> get stdout => _process.stdout;

  @override
  Stream<List<int>> get stderr => _process.stderr;

  @override
  late final Future<void> done;

  @override
  int? get exitCode => _exitCode;

  @override
  void write(List<int> data) {
    if (_exitCode != null) return;
    _process.stdin.add(data);
  }

  @override
  Future<void> close() async {
    if (_exitCode != null) return;
    if (Platform.isWindows) {
      // 经 shell 拉起时 kill() 只结束 cmd.exe，真正的 server 会变孤儿；
      // 按进程树结束。
      await Process.run('taskkill', ['/PID', '${_process.pid}', '/T', '/F']);
    } else {
      _process.kill();
    }
    await done.timeout(const Duration(seconds: 5), onTimeout: () {});
  }
}
