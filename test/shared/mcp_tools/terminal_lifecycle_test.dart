import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/agent/domain/agent_hooks.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/agent_tool_executor.dart';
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

  const taskA = (workspaceId: 'test', taskId: 'a', eventId: 'event');
  const taskB = (workspaceId: 'test', taskId: 'b', eventId: 'event');

  test('同一工作区每个话题独立，人和 AI 双向共用手建与自动终端', () async {
    final a = manager.poolFor(backend, workspaceId: 'test', taskId: 'a');
    final b = manager.poolFor(backend, workspaceId: 'test', taskId: 'b');
    final manual = await a.create(owner: SessionOwner.user, name: 'dev');
    final first = runTerminalTool(ref, 'terminal_execute', {
      'command': 'read answer',
      'workspace': 'untrusted',
    }, invocation: taskA);
    final second = runTerminalTool(ref, 'terminal_execute', {
      'command': 'read answer',
      'session': 'dev',
    }, invocation: taskB);
    await Future<void>.delayed(Duration.zero);
    final auto = b.list().single;
    expect(a.list().single, same(manual));
    expect(manual.name, auto.name);
    expect(auto.owner, SessionOwner.ai);
    expect(auto.id, isNot(manual.id));
    expect(manager.executionFor(taskA), same(manual));
    expect(manager.executionFor(taskB), same(auto));
    manual.writeUserInput('yes\r');
    auto.writeUserInput('no\r');
    expect(backend.shells.first.written.toString(), endsWith('yes\r'));
    expect(backend.shells.last.written.toString(), endsWith('no\r'));
    for (final shell in backend.shells) {
      final nonce = RegExp(
        '__AETHER_DONE_([a-z0-9]+)_',
      ).firstMatch(shell.written.toString())![1];
      shell.emit('\n__AETHER_DONE_${nonce}_0__\n');
    }
    expect((await first).isError, isFalse);
    expect((await second).isError, isFalse);
    expect(await a.acquireDefault(), same(manual));
    expect(await b.acquireDefault(), same(auto));
  });

  test('工具按 ID、同名、无上下文和伪造参数均不能跨话题访问', () async {
    final private = await manager
        .poolFor(backend, workspaceId: 'test', taskId: 'a')
        .create(name: 'dev');
    final other = await manager
        .poolFor(backend, workspaceId: 'test', taskId: 'b')
        .create(name: 'dev');
    backend.shells.first.emit('private-output\n');
    await Future<void>.delayed(Duration.zero);
    for (final caller in [taskB, null]) {
      for (final action in ['list', 'output', 'write', 'interrupt', 'close']) {
        final result = await runTerminalTool(ref, 'terminal_session', {
          'action': action,
          'session_id': private.id,
          'input': 'wrong',
          'taskId': 'a',
        }, invocation: caller);
        if (action == 'list') {
          expect(result.isError, isFalse);
          expect(result.text, isNot(contains(private.id)));
          if (caller != null) expect(result.text, contains(other.id));
        } else {
          expect(result.isError, isTrue);
        }
        expect(result.text, isNot(contains('private-output')));
      }
      final execute = await runTerminalTool(ref, 'terminal_execute', {
        'workspace': 'test',
        'session': private.id,
        'command': 'make',
        'background': true,
      }, invocation: caller);
      expect(execute.isError, isTrue);
    }
    final write = await runTerminalTool(ref, 'terminal_session', {
      'action': 'write',
      'session_id': 'dev',
      'input': 'yes',
    }, invocation: taskB);
    expect(write.isError, isFalse);
    expect(backend.shells.first.written.isEmpty, isTrue);
    expect(backend.shells.last.written.toString(), 'yes\n');
    expect(private.alive, isTrue);
    expect(manager.allSessions(), hasLength(2));
  });

  test('手动半行和 REPL 阻止 AI 修改终端，确认已回到提示符后复用', () async {
    final shared = await manager
        .poolFor(backend, workspaceId: 'test', taskId: 'a')
        .create(owner: SessionOwner.user);
    shared.writeUserInput('python\r');
    for (final action in ['write', 'interrupt', 'close']) {
      final result = await runTerminalTool(ref, 'terminal_session', {
        'action': action,
        'session_id': shared.id,
        'input': 'wrong',
      }, invocation: taskA);
      expect(result.isError, isTrue);
    }
    final command = {
      'session': shared.id,
      'command': 'make',
      'background': true,
    };
    expect(
      (await runTerminalTool(
        ref,
        'terminal_execute',
        command,
        invocation: taskA,
      )).isError,
      isTrue,
    );
    expect(backend.shells.single.written.toString(), 'python\r');
    shared.writeUserInput('exit()\r');
    expect(shared.confirmPrompt(shared.confirmationId), isTrue);
    expect(
      (await runTerminalTool(
        ref,
        'terminal_execute',
        command,
        invocation: taskA,
      )).isError,
      isFalse,
    );
    expect(manager.executionFor(taskA), same(shared));
  });

  test('Hook 使用一次性 Shell、不泄露到聊天列表，也不占用用户或任务终端', () async {
    final chat = await manager.poolFor(backend, workspaceId: 'test').create();
    final task = await manager
        .poolFor(backend, workspaceId: 'test', taskId: 'a')
        .create();
    final pending = runTerminalHook(
      ref,
      command: 'check',
      workspaceId: 'test',
      timeout: const Duration(seconds: 5),
      cwd: '/project',
    );
    await Future<void>.delayed(Duration.zero);
    final hook = manager.allSessions().singleWhere(
      (s) => s.purpose == SessionPurpose.hook,
    );
    expect(chat.busy || task.busy, isFalse);
    expect(hook.currentCommand, "cd '/project' && check");
    final list = await runTerminalTool(ref, 'terminal_session', {
      'action': 'list',
    });
    expect(list.text, contains(chat.id));
    expect(list.text, isNot(contains(hook.id)));
    expect(list.text, isNot(contains(task.id)));
    expect(
      (await runTerminalTool(ref, 'terminal_session', {
        'action': 'output',
        'session_id': hook.id,
      })).isError,
      isTrue,
    );
    final shell = backend.shells.last;
    final nonce = RegExp(
      '__AETHER_DONE_([a-z0-9]+)_',
    ).firstMatch(shell.written.toString())![1];
    shell.emit('ok\n__AETHER_DONE_${nonce}_0__\n');
    expect((await pending).isError, isFalse);
    expect(shell.closeCount, 1);
    expect(manager.allSessions(), unorderedEquals([chat, task]));
  });

  test('Hook 连接超时后关闭迟到的 Shell，未提交命令', () async {
    final gate = backend.connectGate = Completer<void>();
    final result = await runTerminalHook(
      ref,
      command: 'check',
      workspaceId: 'test',
      timeout: const Duration(milliseconds: 30),
    );
    gate.complete();
    await Future<void>.delayed(Duration.zero);
    expect(result.isError, isTrue);
    expect(backend.shells.single.closeCount, 1);
    expect(backend.shells.single.written.isEmpty, isTrue);
    expect(manager.allSessions(), isEmpty);
  });

  test('相同命令带 cwd 仍按真实事件定位，后台中断不影响前台', () async {
    const a = (workspaceId: 'test', taskId: 't', eventId: 'a');
    const b = (workspaceId: 'test', taskId: 't', eventId: 'b');
    const args = {
      'workspace': 'test',
      'command': 'make',
      'cwd': '/project',
      'eventId': 'untrusted',
      'taskId': 'untrusted',
    };
    final first = await runTerminalTool(ref, 'terminal_execute', {
      ...args,
      'background': true,
    }, invocation: a);
    expect(first.text, contains('独立的后台会话'));
    final second = runTerminalTool(
      ref,
      'terminal_execute',
      args,
      invocation: b,
    );
    await Future<void>.delayed(Duration.zero);
    final background = manager.executionFor(a)!;
    final foreground = manager.executionFor(b)!;
    expect(foreground, isNot(same(background)));
    expect(foreground.currentCommand, "cd '/project' && make");
    expect(background.currentCommand, foreground.currentCommand);
    expect(
      manager.executionFor((
        workspaceId: 'test',
        taskId: 'untrusted',
        eventId: 'untrusted',
      )),
      isNull,
    );
    background.interrupt();
    expect(backend.shells.first.written.toString(), contains('\x03'));
    expect(backend.shells.last.written.toString(), isNot(contains('\x03')));
    expect(foreground.markWaitingInput(), isTrue);
    expect(jsonDecode((await second).text)['data']['waitingInput'], isTrue);
    expect(manager.executionFor(b), same(foreground));
    expect(foreground.canMarkWaiting, isFalse);
    await foreground.close();
    expect(manager.executionFor(b), isNull);
  });

  test('指定会话后台提交保持占用，模型参数不能创建执行绑定', () async {
    final result = await runTerminalTool(ref, 'terminal_execute', {
      'workspace': 'test',
      'command': 'make',
      'session': 'named',
      'background': true,
      'invocation': {'workspaceId': 'test', 'eventId': 'a', 'taskId': 't'},
    });
    expect(result.text, contains('指定会话'));
    expect(result.text, isNot(contains('独立的后台会话')));
    final session = manager.allSessions().single;
    expect(session.busy, isTrue);
    expect(session.invocation, isNull);
    expect(session.name, 'named');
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

  test('两路输出同时超过预算时保留 Hook 拒绝原因和净化后的超时摘要', () async {
    final summary = createAgentTimeoutBuffer();
    final pending = runTerminalTool(ref, 'terminal_execute', {
      'workspace': _workspace.id,
      'command': 'check',
      'split_stderr': true,
    }, onOutput: summary.write);
    await Future<void>.delayed(Duration.zero);
    final shell = backend.shells.single;
    final written = shell.written.toString();
    final nonce = RegExp('__AETHER_DONE_([a-z0-9]+)_').firstMatch(written)![1]!;
    final echo = written
        .substring(written.indexOf('__aether_err='))
        .trimRight()
        .replaceAll('\n', '\r\n> ');
    for (final part in 'user@host:~\$ $echo\r\n'.split('')) {
      shell.emit(part);
    }
    shell.emit('开始检查${'O' * 250000}检查结束\r\n__AETHER_');
    shell.emit('ERR_${nonce}__\r\n拒绝原因${'E' * 250000}错误结尾');
    await Future<void>.delayed(Duration.zero);
    final partial = clipAgentTimeoutPartialOutput(summary.render());
    expect(partial, startsWith('开始检查'));
    expect(partial, endsWith('错误结尾'));
    expect(partial, isNot(contains('__AETHER')));
    expect(partial, isNot(contains('printf')));
    expect(summary.retainedLength, lessThanOrEqualTo(4000));
    shell.emit('\r\n__AETHER_DONE_${nonce}_2__\r\n');
    final data =
        jsonDecode((await pending).text)['data'] as Map<String, dynamic>;
    expect(data['stdout'], startsWith('开始检查'));
    expect(data['stdout'], endsWith('检查结束'));
    expect(data['stderr'], startsWith('拒绝原因'));
    expect(data['stderr'], endsWith('错误结尾'));
    expect((data['stdout'] as String).length, lessThanOrEqualTo(30000));
    expect((data['stderr'] as String).length, lessThanOrEqualTo(30000));
    final verdict = interpretAgentHookTerminalResult(data);
    expect(verdict.outcome, AgentHookOutcome.block);
    expect(verdict.message, contains('拒绝原因'));
  });

  test('无回显终端中多行 JSON 的左括号不会被当成 Hook 包装行', () async {
    final pending = runTerminalTool(ref, 'terminal_execute', {
      'workspace': _workspace.id,
      'command': 'check',
      'split_stderr': true,
    });
    await Future<void>.delayed(Duration.zero);
    final shell = backend.shells.single;
    final nonce = RegExp(
      '__AETHER_DONE_([a-z0-9]+)_',
    ).firstMatch(shell.written.toString())![1]!;
    const json = '{\r\n  "decision": "block",\r\n  "reason": "blocked"\r\n}';
    shell.emit('{\r\n');
    shell.emit(json.substring(3));
    shell.emit(
      '\r\n__AETHER_ERR_${nonce}__\r\n\r\n__AETHER_DONE_${nonce}_0__\r\n',
    );
    final data =
        jsonDecode((await pending).text)['data'] as Map<String, dynamic>;
    expect(data['stdout'], json);
    expect(
      interpretAgentHookTerminalResult(data).outcome,
      AgentHookOutcome.block,
    );
    expect(manager.allSessions().single.snapshot(), contains(json));
  });

  test('分流初始化失败不把 shell 的退出码当作命令裁决', () async {
    final pending = runTerminalTool(ref, 'terminal_execute', {
      'workspace': _workspace.id,
      'command': 'check',
      'split_stderr': true,
    });
    await Future<void>.delayed(Duration.zero);
    final shell = backend.shells.single;
    final nonce = RegExp(
      '__AETHER_DONE_([a-z0-9]+)_',
    ).firstMatch(shell.written.toString())![1]!;
    shell.emit('mktemp failed\n__AETHER_DONE_${nonce}_2__\n');
    final result = await pending;
    expect(result.isError, isTrue);
    expect(result.text, contains('临时目录'));
  });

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
