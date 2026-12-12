import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/workspace/application/workspace_session_pool.dart';
import 'package:aetherlink_flutter/features/workspace/domain/workspace.dart';
import 'package:aetherlink_flutter/features/workspace/domain/workspace_session_protocol.dart';

import 'fake_terminal_backend.dart';

void main() {
  late FakeTerminalBackend backend;
  late WorkspaceSessionPoolManager manager;
  late WorkspaceSessionPool a;
  late WorkspaceSessionPool b;
  setUp(() {
    backend = FakeTerminalBackend();
    manager = WorkspaceSessionPoolManager();
    a = manager.poolFor(backend, taskId: 'a', workspaceId: 'w');
    b = manager.poolFor(backend, taskId: 'b', workspaceId: 'w');
  });

  tearDown(() async {
    await manager.closeWorkspace('w');
    await manager.closeWorkspace('new');
  });

  test('同工作区的两个话题各持有自己的默认、命名及后台终端', () async {
    expect(a, isNot(same(b)));
    final user = await a.create(owner: SessionOwner.user);
    final named = await b.acquireDefault(name: 'bg-dev');
    final background = await b.create(
      name: 'test',
      purpose: SessionPurpose.background,
    );
    expect(await a.acquireDefault(), same(user));
    expect(await b.acquireDefault(), same(named));
    expect(await b.acquireDefault(name: 'bg-dev'), same(named));
    expect(manager.taskSessions('a', 'w'), [user]);
    expect(manager.taskSessions('b', 'w'), [named, background]);
    expect(manager.taskSessions('', 'w'), isEmpty);
    expect(manager.taskSessions('a', 'other'), isEmpty);
    await expectLater(
      user.exec('ls'),
      throwsA(isA<WorkspaceSessionException>()),
    );
    await expectLater(
      user.exec(
        'ls',
        invocation: (workspaceId: 'w', taskId: 'b', eventId: 'e'),
      ),
      throwsA(isA<WorkspaceSessionException>()),
    );
    expect(backend.shells.first.written.isEmpty, isTrue);
    await manager.closeWorkspace('w');
    expect(manager.allSessions(), isEmpty);
    expect(backend.shells.every((s) => s.closeCount == 1), isTrue);
  });

  test('首次并发创建共享连接，一个等待者取消不影响其他调用', () async {
    final gate = backend.connectGate = Completer<void>();
    var canceled = false;
    final first = a.acquireDefault(isCanceled: () => canceled);
    final rejected = expectLater(
      first,
      throwsA(isA<WorkspaceSessionException>()),
    );
    final second = a.acquireDefault();
    final third = a.acquireDefault();
    final other = b.acquireDefault();
    expect(backend.shells, hasLength(2));
    canceled = true;
    gate.complete();
    await rejected;
    expect(await second, same(await third));
    expect(await other, isNot(same(await second)));
    expect(backend.shells.first.closeCount, 0);
  });

  test('创建失败释放占位，下一次可重试', () async {
    final gate = backend.connectGate = Completer<void>();
    final failure = expectLater(a.acquireDefault(), throwsStateError);
    gate.completeError(StateError('连接失败'));
    await failure;
    backend.connectGate = null;
    final retry = await a.acquireDefault();
    expect(retry.alive, isTrue);
    expect(a.list().single, same(retry));
  });

  for (final deleting in [true, false]) {
    test('连接未返回时失效，迟到的 Shell 无写入，不会复活。删除=$deleting', () async {
      final valid = manager.taskGuard('a', 'w');
      final gate = backend.connectGate = Completer<void>();
      final rejected = expectLater(
        a.acquireDefault(environment: {'X': 'private'}),
        throwsA(isA<WorkspaceSessionException>()),
      );
      await manager.releaseTask('a', 'w', deleting: deleting);
      manager.resumeTask('a', 'new');
      gate.complete();
      await rejected;
      expect(valid(), isFalse);
      expect(backend.shells.single.closeCount, 1);
      expect(backend.shells.single.written.isEmpty, isTrue);
      expect(manager.allSessions(), isEmpty);
      expect(manager.acceptsTask('a', 'new'), !deleting);
      expect(manager.acceptsTask('a', 'w'), isFalse);
      expect(manager.acceptsTask('b', 'w'), isTrue);
      await expectLater(a.create(), throwsA(isA<WorkspaceSessionException>()));
    });
  }

  test('工作区端点变化使旧配置下所有话题的池同时失效', () async {
    final first = await a.create();
    final second = await b.create();
    manager.poolFor(FakeTerminalBackend(), workspaceId: 'w', taskId: 'a');
    expect(first.alive || second.alive, isFalse);
    await expectLater(b.create(), throwsA(isA<WorkspaceSessionException>()));
  });

  test('同一配置下手动和自动终端共享工作区目录与独立 HOME', () {
    final workspace = Workspace(
      id: 'w',
      name: 'demo',
      root: '/project',
      isolatedHome: true,
      backendType: WorkspaceBackendType.ssh,
      lastOpenedAt: DateTime(2026),
    );
    final manual = workspaceTerminalEnvironment(workspace, automated: false);
    final auto = workspaceTerminalEnvironment(workspace, automated: true);
    expect(manual['HOME'], workspace.isolatedHomePath);
    expect(manual['WORKSPACE_ROOT'], '/project');
    expect(manual.containsKey('GIT_ASKPASS'), isFalse);
    expect(auto, {...manual, ...kAgentNonInteractiveEnv});
  });
}
