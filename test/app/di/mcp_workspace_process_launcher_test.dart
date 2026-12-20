import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/app/di/mcp_workspace_process_launcher.dart';
import 'package:aetherlink_flutter/features/workspace/application/mock_workspace_backend.dart';
import 'package:aetherlink_flutter/features/workspace/domain/workspace_backend.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_exceptions.dart';

class _Session implements WorkspaceProcessSession {
  final written = <List<int>>[];
  bool isClosed = false;

  @override
  Stream<List<int>> get stdout => const Stream.empty();

  @override
  Stream<List<int>> get stderr => const Stream.empty();

  @override
  void write(List<int> data) => written.add(data);

  @override
  Future<void> get done => Completer<void>().future;

  @override
  int? get exitCode => 7;

  @override
  Future<void> close() async => isClosed = true;
}

class _ExecBackend extends MockWorkspaceBackend {
  _ExecBackend({this.canExec = true});

  final bool canExec;
  final session = _Session();
  String? command;
  String? workingDirectory;
  Map<String, String>? environment;

  @override
  WorkspaceCapabilities get capabilities => WorkspaceCapabilities(
    canExec: canExec,
    canWatch: false,
    isRemote: false,
    canWrite: false,
  );

  @override
  Future<WorkspaceProcessSession> startProcess(
    String command, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) async {
    this.command = command;
    this.workingDirectory = workingDirectory;
    this.environment = environment;
    return session;
  }
}

const _server = McpServer(
  id: 's',
  name: 'local',
  type: McpServerType.stdio,
  command: ' npx ',
  args: ['-y', 'a b', "it's"],
  env: {'KEY': 'value'},
  cwd: ' /root/project ',
  workspaceId: ' ws-1 ',
);

void main() {
  test('只负责选了工作区的服务器', () {
    final launcher = WorkspaceMcpProcessLauncher((_) async => _ExecBackend());

    expect(launcher.canLaunch(_server), isTrue);
    expect(launcher.canLaunch(_server.copyWith(workspaceId: null)), isFalse);
    expect(launcher.canLaunch(_server.copyWith(workspaceId: '  ')), isFalse);
  });

  test('在所选工作区后端拉起：参数逐个转义，命令保持原样', () async {
    final backend = _ExecBackend();
    String? resolvedId;
    final launcher = WorkspaceMcpProcessLauncher((id) async {
      resolvedId = id;
      return backend;
    });

    final process = await launcher.launch(_server);

    expect(resolvedId, 'ws-1');
    expect(backend.command, r"npx '-y' 'a b' 'it'\''s'");
    expect(backend.workingDirectory, '/root/project');
    expect(backend.environment, {'KEY': 'value'});

    process.write([1, 2]);
    expect(backend.session.written, [
      [1, 2],
    ]);
    expect(process.exitCode, 7);
    await process.close();
    expect(backend.session.isClosed, isTrue);
  });

  test('未填工作目录时交给后端用默认目录', () async {
    final backend = _ExecBackend();
    final launcher = WorkspaceMcpProcessLauncher((_) async => backend);

    await launcher.launch(_server.copyWith(cwd: '  '));

    expect(backend.workingDirectory, isNull);
  });

  test('后端不能执行命令（如 SAF）时报错', () async {
    final launcher = WorkspaceMcpProcessLauncher(
      (_) async => _ExecBackend(canExec: false),
    );

    await expectLater(
      launcher.launch(_server),
      throwsA(isA<McpTransportException>()),
    );
  });
}