import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/workspace/application/workspace_backend_provider.dart';
import 'package:aetherlink_flutter/features/workspace/application/workspace_session_pool.dart';
import 'package:aetherlink_flutter/features/workspace/application/workspace_store.dart';
import 'package:aetherlink_flutter/features/workspace/domain/workspace.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/terminal/terminal_tools.dart';

import '../../features/workspace/fake_terminal_backend.dart';

final _workspace = Workspace(
  id: 'test',
  name: 'terminal',
  backendType: WorkspaceBackendType.ssh,
  root: '/project',
  lastOpenedAt: DateTime(2026),
);

class _TestWorkspaces extends WorkspaceStore {
  @override
  Future<List<Workspace>> build() async => [_workspace];
}

void main() {
  late FakeTerminalBackend backend;
  late ProviderContainer container;
  late Ref ref;
  late WorkspaceSessionPoolManager manager;

  setUp(() {
    backend = FakeTerminalBackend();
    container = ProviderContainer(
      overrides: [
        workspaceStoreProvider.overrideWith(_TestWorkspaces.new),
        workspaceBackendProvider(_workspace).overrideWithValue(backend),
      ],
    );
    ref = container.read(Provider<Ref>((ref) => ref));
    manager = ref.read(workspaceSessionPoolManagerProvider);
  });

  tearDown(() async {
    await manager.closeWorkspace(_workspace.id);
    container.dispose();
  });

  for (final background in [false, true]) {
    test('terminal_execute 取消尚未提交的命令，background=$background', () async {
      final gate = backend.connectGate = Completer<void>();
      final cancel = Completer<void>();
      final result = runTerminalTool(
        ref,
        'terminal_execute',
        {
          'workspace': _workspace.id,
          'command': 'echo ready',
          'background': background,
        },
        cancelSignal: cancel.future,
        isCanceled: () => cancel.isCompleted,
      );
      await Future<void>.delayed(Duration.zero);
      final shell = backend.shells.single;
      gate.complete();
      cancel.complete();
      expect((await result).isError, isTrue);
      expect(shell.written.isEmpty, isTrue);
      expect(shell.closeCount, 1);
      expect(manager.allSessions(), isEmpty);
    });
  }

  for (final action in ['write', 'interrupt', 'close']) {
    test('解析目标期间取消 $action 不会操作原会话', () async {
      final session = await manager
          .poolFor(backend, workspaceId: _workspace.id)
          .create();
      final cancel = Completer<void>();
      final result = runTerminalTool(ref, 'terminal_session', {
        'workspace': _workspace.id,
        'action': action,
        'session_id': session.id,
        'input': 'yes',
      }, cancelSignal: cancel.future);
      cancel.complete();
      expect((await result).isError, isTrue);
      expect(backend.shells.single.written.isEmpty, isTrue);
      expect(session.alive, isTrue);
    });
  }

  test('中断确认期间禁止工具写入 stdin，保留查看和显式关闭', () async {
    final session = await manager
        .poolFor(backend, workspaceId: _workspace.id)
        .create();
    await session.exec('task', background: true);
    session.interrupt();
    final shell = backend.shells.single;
    final before = shell.written.toString();
    Future<bool> failed(String action) async =>
        (await runTerminalTool(ref, 'terminal_session', {
          'workspace': _workspace.id,
          'action': action,
          'session_id': session.id,
          'keys': ['ctrl-c'],
        })).isError;
    expect(await failed('write'), isTrue);
    expect(await failed('interrupt'), isTrue);
    expect(await failed('output'), isFalse);
    expect(shell.written.toString(), before);
    expect(await failed('close'), isFalse);
    expect(session.alive, isFalse);
  });
}
