import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';
import 'package:aetherlink_flutter/shared/mcp_client/process/local_process_launcher.dart';

const _server = McpServer(
  id: 's',
  name: 'local',
  type: McpServerType.stdio,
  command: 'npx',
);

void main() {
  group('canLaunch', () {
    test('桌面端负责未选工作区的服务器', () {
      const launcher = LocalMcpProcessLauncher(isSupported: true);

      expect(launcher.canLaunch(_server), isTrue);
      expect(launcher.canLaunch(_server.copyWith(workspaceId: '  ')), isTrue);
      expect(launcher.canLaunch(_server.copyWith(workspaceId: 'ws')), isFalse);
    });

    test('移动端一律不负责', () {
      const launcher = LocalMcpProcessLauncher(isSupported: false);

      expect(launcher.canLaunch(_server), isFalse);
    });
  });

  // 真实拉起系统自带的小命令，验证本机进程的收发与结束。
  group('launch（真实进程）', () {
    const launcher = LocalMcpProcessLauncher(isSupported: true);

    test('环境变量传给进程，stdout 可读，退出码可得', () async {
      final process = await launcher.launch(
        _server.copyWith(
          command: Platform.isWindows ? 'echo' : 'sh',
          args: Platform.isWindows
              ? const ['%MCP_TEST_KEY%']
              : const ['-c', r'echo "$MCP_TEST_KEY"'],
          env: const {'MCP_TEST_KEY': 'from-env'},
        ),
      );

      final output = await utf8.decoder.bind(process.stdout).join();
      await process.done;

      expect(output.trim(), 'from-env');
      expect(process.exitCode, 0);
    });

    test('close 结束仍在运行的进程', () async {
      final process = await launcher.launch(
        _server.copyWith(
          command: Platform.isWindows ? 'ping' : 'sleep',
          args: Platform.isWindows
              ? const ['-n', '60', '127.0.0.1']
              : const ['60'],
        ),
      );
      process.stdout.drain<void>().ignore();
      process.stderr.drain<void>().ignore();

      await process.close();
      await process.done.timeout(const Duration(seconds: 10));

      expect(process.exitCode, isNotNull);
    });
  }, skip: Platform.isAndroid || Platform.isIOS);
}