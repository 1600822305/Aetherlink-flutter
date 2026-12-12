import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/app/di/agent_terminal_access.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_task_providers.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_task_selectors.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_terminal_focus.dart';
import 'package:aetherlink_flutter/features/agent/application/timeline_view.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_event.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_task.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/workbench/workbench_focus_tab.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/workbench/workbench_terminal_tab.dart';
import 'package:aetherlink_flutter/features/workspace/presentation/mobile/session_terminal.dart';

import '../workspace/fake_terminal_backend.dart';

final _task = AgentTask(
  id: 't',
  profileId: 'p',
  title: 'task',
  workspaceId: 'w',
  workspaceName: 'w',
  status: AgentTaskStatus.running,
  mode: AgentSessionMode.code,
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
);

ToolCallEvent _event({
  String id = 'e',
  String? action,
  String? result,
  String? args,
}) => ToolCallEvent(
  id: id,
  seq: 1,
  at: DateTime(2026),
  toolName: action == null ? 'terminal_execute' : 'terminal_session',
  argSummary: 'make',
  argsDetail: args ?? jsonEncode({'action': action, 'session': 'named'}),
  resultDetail: result,
  state: result == null
      ? AgentToolCallState.running
      : AgentToolCallState.success,
);

String _success(Map<String, dynamic> data) =>
    jsonEncode({'success': true, 'data': data});

void main() {
  late WorkspaceSessionPoolManager manager;
  late FakeTerminalBackend backend;
  late PooledWorkspaceSession session;
  const invocation = (workspaceId: 'w', taskId: 't', eventId: 'e');

  setUp(() async {
    manager = WorkspaceSessionPoolManager();
    backend = FakeTerminalBackend();
    session = await manager
        .poolFor(backend, workspaceId: 'w', taskId: 't')
        .create(name: 'named');
  });
  tearDown(() => manager.closeWorkspace('w'));

  AgentTerminalTarget? resolve(
    ToolCallEvent event, {
    String task = 't',
    String workspace = 'w',
  }) => resolveTerminalTarget(
    manager,
    workspaceId: workspace,
    taskId: task,
    event: event,
  );

  test('列表由用户选择，拒绝列表首项、嵌套正文和截断结果', () {
    final list = _event(
      action: 'list',
      result: _success({
        'sessions': [
          {'sessionId': 's1'},
          {'sessionId': 's2'},
        ],
      }),
    );
    expect(terminalListIds(list), {'s1', 's2'});
    expect(terminalToolSessionId(list), isNull);
    expect(resolve(list), isNull);
    for (final result in [
      _success({
        'stdout': {'sessionId': session.id},
      }),
      '{"success":true,"data":{"sessionId":"${session.id}",',
      '{"success":false,"data":{"sessionId":"${session.id}"}}',
      _success({'sessionId': 'named'}),
    ]) {
      expect(resolve(_event(result: result)), isNull);
    }
    expect(resolve(_event(args: '{"session":"${session.id}"}')), isNull);
    expect(resolve(_event(args: 'not json')), isNull);
  });

  test('会话操作只认成功结果的单一 ID，查找受工作区约束', () {
    final result = _success({'sessionId': session.id});
    for (final action in ['output', 'write', 'interrupt']) {
      final event = _event(action: action, result: result);
      expect(resolve(event)?.session, same(session));
      expect(resolve(event)?.canControl, isFalse);
      expect(resolve(event, workspace: 'other'), isNull);
    }
    expect(resolve(_event(action: 'close', result: result)), isNull);
    expect(resolve(_event(action: 'list', result: result)), isNull);
    expect(resolve(_event(action: 'unknown', result: result)), isNull);
  });

  test('同一会话连续执行，提前返回后保留控制，旧按钮无法操作新命令', () async {
    final pending = session.exec('make', invocation: invocation);
    final first = resolve(_event())!;
    expect(resolve(_event(), task: 'other'), isNull);
    expect(resolve(_event(id: 'other')), isNull);
    expect(first.markWaiting(), isTrue);
    expect((await pending).waitingInput, isTrue);
    final old = _event(
      result: _success({'sessionId': session.id, 'waitingInput': true}),
    );
    expect(resolve(old)?.canControl, isTrue);
    final shell = backend.shells.single;
    final nonce = RegExp(
      '__AETHER_DONE_([a-z0-9]+)_',
    ).firstMatch(shell.written.toString())![1];
    shell.emit('\r\n__AETHER_DONE_${nonce}_0__\r\n');
    await Future<void>.delayed(Duration.zero);
    expect(manager.executionFor(invocation), isNull);
    final idle = resolve(old)!;
    expect(idle.canControl, isFalse);
    expect(first.isCurrent, isFalse);
    final next = session.exec(
      'make',
      invocation: (workspaceId: 'w', taskId: 't', eventId: 'b'),
    );
    final current = resolve(_event(id: 'b'))!;
    expect(current.executionId, isNot(first.executionId));
    expect(idle.isCurrent, isFalse);
    expect(first.markWaiting(), isFalse);
    expect(first.interrupt(), isFalse);
    expect(resolve(old), isNull);
    expect(session.canMarkWaiting, isTrue);
    expect(shell.written.toString(), isNot(contains('\x03')));
    expect(current.interrupt(), isTrue);
    expect(current.interrupt(), isFalse);
    expect((await next).canceled, isTrue);
  });

  test('已存在的空闲会话在提交、提前返回和真实退出时刷新 UI 绑定', () async {
    final container = ProviderContainer(
      overrides: [
        agentTaskProvider('t').overrideWithValue(_task),
        agentSessionPoolManagerProvider.overrideWithValue(manager),
      ],
    );
    addTearDown(container.dispose);
    final provider = agentTerminalTargetProvider((
      taskId: 't',
      event: _event(),
    ));
    final states = <bool?>[];
    container.listen(
      provider,
      (_, target) => states.add(target?.session.canMarkWaiting),
      fireImmediately: true,
    );
    final pending = session.exec('make', invocation: invocation);
    await container.pump();
    final target = container.read(provider)!;
    expect(target.markWaiting(), isTrue);
    await pending;
    await container.pump();
    await session.close();
    await container.pump();
    expect(states, [null, true, false, null]);
  });

  testWidgets('焦点页识别工具已返回的后台执行，中断只影响对应命令', (tester) async {
    await session.exec('make', invocation: invocation, background: true);
    final other = await manager
        .poolFor(backend, workspaceId: 'w', taskId: 't')
        .create();
    final pending = other.exec(
      'make',
      invocation: (workspaceId: 'w', taskId: 't', eventId: 'other'),
    );
    final event = _event(
      result: _success({'sessionId': session.id, 'background': true}),
    );
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            agentTaskProvider('t').overrideWithValue(_task),
            agentTaskEventsProvider(
              't',
            ).overrideWith((ref) => Stream.value([event])),
            agentTimelineProvider('t').overrideWithValue(
              AgentTimelineFold().fold([event], collapse: false, running: true),
            ),
            agentSessionPoolManagerProvider.overrideWithValue(manager),
            terminalFontSizeProvider.overrideWithBuild((ref, notifier) => 13),
          ],
          child: MaterialApp(
            home: Scaffold(body: WorkbenchFocusTab(task: _task)),
          ),
        ),
      );
      await tester.pump(Duration.zero);
      await tester.pump(Duration.zero);
      expect(find.text('命令仍在运行'), findsOneWidget);
      expect(find.text('在等输入'), findsNothing);
      await tester.tap(find.text('中断'));
      await tester.pump(Duration.zero);
      expect(backend.shells.first.written.toString(), contains('\x03'));
      expect(backend.shells.last.written.toString(), isNot(contains('\x03')));
      expect(other.canMarkWaiting, isTrue);
      expect(find.text('已请求中断'), findsOneWidget);
    } finally {
      other.markWaitingInput();
      await pending;
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 4));
      await tester.runAsync(() => manager.closeWorkspace('w'));
    }
  });

  testWidgets('工作台精确跳转并回答，隐藏或命令换代后旧视图没有输入权限', (tester) async {
    final selected = await manager
        .poolFor(backend, workspaceId: 'w', taskId: 't')
        .create(name: 'named');
    final pending = selected.exec('make', invocation: invocation);
    selected.markWaitingInput();
    await pending;
    final container = ProviderContainer(
      overrides: [
        agentTaskProvider('t').overrideWithValue(_task),
        agentSessionPoolManagerProvider.overrideWithValue(manager),
        terminalFontSizeProvider.overrideWithBuild((ref, notifier) => 13),
      ],
    );
    addTearDown(container.dispose);
    final target = resolve(_event())!;
    container.read(agentTerminalFocusProvider.notifier).request(target);
    Future<void> show(bool active) async {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: WorkbenchTerminalTab(task: _task, active: active),
            ),
          ),
        ),
      );
      await tester.pump(Duration.zero);
    }

    await show(true);
    final view = tester
        .widget<AiSessionStatusBar>(find.byType(AiSessionStatusBar))
        .view;
    expect(view.session, same(selected));
    expect(session.hasViewers, isFalse);
    expect(selected.hasViewers, isTrue);
    view.terminal.textInput('yes');
    final shell = backend.shells.last;
    expect(shell.written.toString(), endsWith('yes'));
    await show(false);
    view.terminal.textInput('hidden');
    expect(selected.hasViewers, isFalse);
    expect(shell.written.toString(), endsWith('yes'));
    await show(true);
    final nonce = RegExp(
      '__AETHER_DONE_([a-z0-9]+)_',
    ).firstMatch(shell.written.toString())![1];
    shell.emit('\r\n__AETHER_DONE_${nonce}_0__\r\n');
    await tester.pump(Duration.zero);
    await selected.exec(
      'make',
      background: true,
      invocation: (workspaceId: 'w', taskId: 't', eventId: 'new'),
    );
    view.terminal.textInput('stale');
    await tester.pump(Duration.zero);
    expect(shell.written.toString(), isNot(contains('stale')));
    expect(find.byType(AiSessionStatusBar), findsNothing);
    expect(find.textContaining('请选择会话'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(Duration.zero);
    await tester.runAsync(() => manager.closeWorkspace('w'));
  });

  testWidgets('手选会话的键盘粘贴在执行换代后取消，目标未变时正常粘贴', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    var clipboard = Completer<Map<String, String>>();
    var reads = 0;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method != 'Clipboard.getData') return null;
      reads++;
      return clipboard.future;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          agentTaskProvider('t').overrideWithValue(_task),
          agentSessionPoolManagerProvider.overrideWithValue(manager),
          terminalFontSizeProvider.overrideWithBuild((ref, notifier) => 13),
        ],
        child: MaterialApp(
          home: Scaffold(body: WorkbenchTerminalTab(task: _task, active: true)),
        ),
      ),
    );
    await tester.pump(Duration.zero);
    final view = tester
        .widget<AiSessionStatusBar>(find.byType(AiSessionStatusBar))
        .view;
    void paste() {
      Actions.invoke(
        view.focusNode.context!,
        const PasteTextIntent(SelectionChangedCause.keyboard),
      );
    }

    paste();
    await tester.pump();
    expect(reads, 1);
    await session.exec(
      'make',
      background: true,
      invocation: (workspaceId: 'w', taskId: 't', eventId: 'new'),
    );
    clipboard.complete({'text': 'stale'});
    await tester.pump(Duration.zero);
    final shell = backend.shells.single;
    expect(shell.written.toString(), isNot(contains('stale')));
    clipboard = Completer();
    paste();
    clipboard.complete({'text': 'valid'});
    await tester.pump(Duration.zero);
    expect(shell.written.toString(), endsWith('valid'));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(Duration.zero);
    await tester.runAsync(() => manager.closeWorkspace('w'));
  });

  test('只消费对应跳转请求，目标换代后禁止重发', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final provider = agentTerminalFocusProvider;
    final notifier = container.read(provider.notifier);
    final idle = AgentTerminalTarget('t', session);
    notifier.request(idle);
    final first = container.read(provider)!;
    expect(first.taskId, 't');
    expect(first.fresh, isTrue);
    await session.exec('make', invocation: invocation, background: true);
    final next = resolve(_event())!;
    notifier.request(next);
    notifier.consume(first);
    expect(container.read(provider)?.target, same(next));
    notifier.consume(container.read(provider)!);
    notifier.request(idle);
    expect(container.read(provider), isNull);
  });
}
