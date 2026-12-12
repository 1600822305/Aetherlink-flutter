import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/app/di/agent_terminal_access.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_task_providers.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_task_selectors.dart';
import 'package:aetherlink_flutter/features/agent/application/timeline_view.dart';
import 'package:aetherlink_flutter/features/agent/application/workbench_terminal_controller.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_event.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_task.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/workbench/workbench_page.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/workbench/workbench_terminal_tab.dart';
import 'package:aetherlink_flutter/features/workspace/application/workspace_store.dart';
import 'package:aetherlink_flutter/features/workspace/domain/workspace.dart';
import 'package:aetherlink_flutter/features/workspace/presentation/mobile/session_terminal.dart';
import 'package:aetherlink_flutter/features/workspace/presentation/mobile/terminal_extra_keys.dart';

import '../workspace/fake_terminal_backend.dart';

AgentTask _task(String id, {String workspaceId = 'w'}) => AgentTask(
  id: id,
  profileId: 'p',
  title: id,
  workspaceId: workspaceId,
  workspaceName: workspaceId,
  status: AgentTaskStatus.running,
  mode: AgentSessionMode.code,
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
);

void main() {
  late WorkspaceSessionPoolManager manager;
  late FakeTerminalBackend backend;

  setUp(() {
    manager = WorkspaceSessionPoolManager();
    backend = FakeTerminalBackend();
  });

  tearDown(() async {
    await manager.closeWorkspace('w');
    await manager.closeWorkspace('w2');
    await manager.closeWorkspace('saf');
  });

  test('Controller 在工作区变化时重置选中会话、跟随目标与只读历史', () async {
    final s1 = await manager
        .poolFor(backend, workspaceId: 'w', taskId: 't')
        .create(name: 'first');
    final s2 = await manager
        .poolFor(backend, workspaceId: 'w', taskId: 't')
        .create(name: 'second');
    var currentTask = _task('t', workspaceId: 'w');
    final container = ProviderContainer(
      overrides: [
        agentTaskProvider('t').overrideWith((ref) => currentTask),
        agentSessionPoolManagerProvider.overrideWithValue(manager),
        agentTerminalCapabilityProvider(
          'w',
        ).overrideWithValue((canExec: true, unavailableReason: null)),
        agentTerminalCapabilityProvider(
          'w2',
        ).overrideWithValue((canExec: true, unavailableReason: null)),
      ],
    );
    addTearDown(container.dispose);

    final sub = container.listen(
      workbenchTerminalControllerProvider('t'),
      (_, __) {},
      fireImmediately: true,
    );
    addTearDown(sub.close);

    expect(sub.read().activeSession, same(s1));
    container
        .read(workbenchTerminalControllerProvider('t').notifier)
        .selectSession(s2.id);
    expect(sub.read().activeSession, same(s2));

    // 工作区切换：释放原任务并切到 w2。
    await manager.releaseTask('t', 'w', deleting: false);
    manager.resumeTask('t', 'w2');
    currentTask = _task('t', workspaceId: 'w2');
    container.invalidate(agentTaskProvider('t'));
    await container.pump();

    expect(sub.read().workspaceId, 'w2');
    expect(sub.read().selectedSessionId, isNull);
    expect(sub.read().closedSession, isNull);
    expect(sub.read().followTarget, isNull);
    expect(sub.read().isEmpty, isTrue);
  });

  test('SAF 工作区通过 DI seam 解析为不可执行且提供明确说明', () {
    final safWorkspace = Workspace(
      id: 'saf',
      name: '手机目录',
      backendType: WorkspaceBackendType.localSaf,
      root: 'content://tree/demo',
      lastOpenedAt: DateTime(2026),
    );
    final container = ProviderContainer(
      overrides: [
        workspaceStoreProvider.overrideWithBuild(
          (ref, notifier) async => [safWorkspace],
        ),
      ],
    );
    addTearDown(container.dispose);

    return container.read(workspaceStoreProvider.future).then((_) {
      final cap = container.read(agentTerminalCapabilityProvider('saf'));
      expect(cap.canExec, isFalse);
      expect(cap.unavailableReason, contains('SAF'));
    });
  });

  testWidgets('纯 SAF 工作区空态展示不支持命令执行并隐藏新建入口', (tester) async {
    final safTask = _task('t-saf', workspaceId: 'saf');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          agentTaskProvider('t-saf').overrideWithValue(safTask),
          agentSessionPoolManagerProvider.overrideWithValue(manager),
          agentTerminalCapabilityProvider('saf').overrideWithValue((
            canExec: false,
            unavailableReason: '当前工作区不支持命令执行（纯 SAF 本地目录）',
          )),
          terminalFontSizeProvider.overrideWithBuild((ref, notifier) => 13),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: WorkbenchTerminalTab(task: safTask, active: true),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('不支持命令执行'), findsOneWidget);
    expect(find.text('新建会话'), findsNothing);
    expect(find.byIcon(LucideIcons.plus), findsNothing);
  });

  testWidgets('在聊天、终端和焦点之间切换，隐藏期间暂停订阅，恢复后输出不中断、不重复', (tester) async {
    await manager
        .poolFor(backend, workspaceId: 'w', taskId: 't')
        .create(name: 'main');
    final shell = backend.shells.single;
    final task = _task('t');
    final container = ProviderContainer(
      overrides: [
        agentTaskProvider('t').overrideWithValue(task),
        agentTaskEventsProvider(
          't',
        ).overrideWith((ref) => Stream.value(const <AgentEvent>[])),
        agentTimelineProvider('t').overrideWithValue(
          AgentTimelineFold().fold(const [], collapse: false, running: false),
        ),
        agentSessionPoolManagerProvider.overrideWithValue(manager),
        terminalFontSizeProvider.overrideWithBuild((ref, notifier) => 13),
      ],
    );
    addTearDown(container.dispose);

    Future<void> showWorkbench(bool active) async {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: WorkbenchPage(task: task, active: active),
            ),
          ),
        ),
      );
      await tester.pump(Duration.zero);
    }

    await showWorkbench(true);
    final view = tester
        .widget<AiSessionStatusBar>(find.byType(AiSessionStatusBar))
        .view;
    expect(view.isSubscribed, isTrue);

    shell.emit('before-switch\r\n');
    await tester.pump(Duration.zero);
    expect(view.terminal.buffer.getText(), contains('before-switch'));

    // 切到「焦点」tab：终端视图仍在 Offstage 里但暂停订阅与解析。
    await tester.tap(find.text('焦点'));
    await tester.pumpAndSettle();
    expect(view.isSubscribed, isFalse);
    shell.emit('during-focus\r\n');
    await tester.pump(Duration.zero);
    expect(view.terminal.buffer.getText(), isNot(contains('during-focus')));

    // 滑回聊天（WorkbenchPage active=false）。
    await showWorkbench(false);
    expect(view.isSubscribed, isFalse);
    shell.emit('during-chat\r\n');
    await tester.pump(Duration.zero);
    expect(view.terminal.buffer.getText(), isNot(contains('during-chat')));

    // 回到工作台并切回「终端」tab：按游标补齐全部增量且无重复。
    await showWorkbench(true);
    await tester.tap(find.text('终端'));
    await tester.pumpAndSettle();
    expect(view.isSubscribed, isTrue);

    shell.emit('after-return\r\n');
    await tester.pump(Duration.zero);

    final text = view.terminal.buffer.getText();
    expect(RegExp('before-switch').allMatches(text), hasLength(1));
    expect(RegExp('during-focus').allMatches(text), hasLength(1));
    expect(RegExp('during-chat').allMatches(text), hasLength(1));
    expect(RegExp('after-return').allMatches(text), hasLength(1));
    expect(
      text.indexOf('before-switch'),
      lessThan(text.indexOf('during-focus')),
    );
    expect(text.indexOf('during-focus'), lessThan(text.indexOf('during-chat')));
    expect(text.indexOf('during-chat'), lessThan(text.indexOf('after-return')));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(Duration.zero);
    await tester.runAsync(() => manager.closeWorkspace('w'));
  });

  testWidgets('粘贴期间切换任务，迟到的剪贴板内容不会写入旧任务或新任务', (tester) async {
    await manager
        .poolFor(backend, workspaceId: 'w', taskId: 'a')
        .create(name: 'a-term');
    await manager
        .poolFor(backend, workspaceId: 'w', taskId: 'b')
        .create(name: 'b-term');
    final taskA = _task('a');
    final taskB = _task('b');
    final messenger = tester.binding.defaultBinaryMessenger;
    final clipboard = Completer<Map<String, String>>();
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return clipboard.future;
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    final container = ProviderContainer(
      overrides: [
        agentTaskProvider('a').overrideWithValue(taskA),
        agentTaskProvider('b').overrideWithValue(taskB),
        agentSessionPoolManagerProvider.overrideWithValue(manager),
        terminalFontSizeProvider.overrideWithBuild((ref, notifier) => 13),
      ],
    );
    addTearDown(container.dispose);

    Future<void> mountTask(AgentTask task) async {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: WorkbenchTerminalTab(task: task, active: true),
            ),
          ),
        ),
      );
      await tester.pump(Duration.zero);
    }

    await mountTask(taskA);
    final viewA = tester
        .widget<AiSessionStatusBar>(find.byType(AiSessionStatusBar))
        .view;
    final pasteFuture = viewA.pasteClipboard(
      tester.element(find.byType(WorkbenchTerminalTab)),
    );
    await tester.pump();

    // 剪贴板尚未返回时切换到任务 B。
    await mountTask(taskB);
    clipboard.complete({'text': 'cross-task-paste'});
    await pasteFuture;
    await tester.pump(Duration.zero);

    expect(backend.shells.first.written.toString(), isEmpty);
    expect(backend.shells.last.written.toString(), isEmpty);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(Duration.zero);
    await tester.runAsync(() => manager.closeWorkspace('w'));
  });

  testWidgets('SSH 断连与 PRoot 退出进入只读历史态，保留退出输出且禁止写入', (tester) async {
    final ssh = await manager
        .poolFor(backend, workspaceId: 'w', taskId: 't')
        .create(name: 'ssh-dev');
    final proot = await manager
        .poolFor(backend, workspaceId: 'w', taskId: 't')
        .create(name: 'proot-dev');
    final sshShell = backend.shells[0];
    final prootShell = backend.shells[1];
    final task = _task('t');

    final container = ProviderContainer(
      overrides: [
        agentTaskProvider('t').overrideWithValue(task),
        agentSessionPoolManagerProvider.overrideWithValue(manager),
        agentTerminalCapabilityProvider(
          'w',
        ).overrideWithValue((canExec: true, unavailableReason: null)),
        terminalFontSizeProvider.overrideWithBuild((ref, notifier) => 13),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(body: WorkbenchTerminalTab(task: task, active: true)),
        ),
      ),
    );
    await tester.pump(Duration.zero);

    sshShell.emit('ssh: broken pipe\r\n');
    await tester.pump(Duration.zero);
    final sshView = tester
        .widget<AiSessionStatusBar>(find.byType(AiSessionStatusBar))
        .view;
    expect(sshView.session, same(ssh));

    // SSH 异常断连。
    sshShell.failOutput();
    await tester.pump(Duration.zero);
    await tester.pump(Duration.zero);

    expect(find.text('会话已关闭 · 仅可查看历史'), findsOneWidget);
    expect(find.byType(TerminalExtraKeysBar), findsNothing);
    expect(sshView.terminal.buffer.getText(), contains('ssh: broken pipe'));
    sshView.terminal.textInput('should-not-write');
    expect(sshShell.written.isEmpty, isTrue);

    // 切到仍在运行的 PRoot 会话，隐藏后 PRoot 自然退出，再切回能补齐退出前输出。
    await tester.tap(find.textContaining('proot-dev'));
    await tester.pump(Duration.zero);
    await tester.pump(Duration.zero);
    final prootView = tester
        .widget<AiSessionStatusBar>(find.byType(AiSessionStatusBar))
        .view;
    expect(prootView.session, same(proot));

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(body: WorkbenchTerminalTab(task: task, active: false)),
        ),
      ),
    );
    await tester.pump(Duration.zero);
    prootShell.emit('proot exited cleanly\r\n');
    await tester.pump(Duration.zero);
    await prootShell.endOutput();
    await tester.pump(Duration.zero);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(body: WorkbenchTerminalTab(task: task, active: true)),
        ),
      ),
    );
    await tester.pump(Duration.zero);
    expect(find.text('会话已关闭 · 仅可查看历史'), findsOneWidget);
    expect(
      prootView.terminal.buffer.getText(),
      contains('proot exited cleanly'),
    );

    // 点「关闭视图」回到空态。
    await tester.tap(find.text('关闭视图'));
    await tester.pump(Duration.zero);
    expect(find.text('新建会话'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(Duration.zero);
  });

  testWidgets('App 切到后台暂停订阅与占用，回到前台后补齐增量输出且不重复', (tester) async {
    final session = await manager
        .poolFor(backend, workspaceId: 'w', taskId: 't')
        .create(name: 'main');
    final shell = backend.shells.single;
    final task = _task('t');

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          agentTaskProvider('t').overrideWithValue(task),
          agentSessionPoolManagerProvider.overrideWithValue(manager),
          terminalFontSizeProvider.overrideWithBuild((ref, notifier) => 13),
        ],
        child: MaterialApp(
          home: Scaffold(body: WorkbenchTerminalTab(task: task, active: true)),
        ),
      ),
    );
    await tester.pump(Duration.zero);

    final view = tester
        .widget<AiSessionStatusBar>(find.byType(AiSessionStatusBar))
        .view;
    expect(view.isSubscribed, isTrue);
    expect(session.hasViewers, isTrue);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(Duration.zero);
    expect(view.isSubscribed, isFalse);
    expect(session.hasViewers, isFalse);

    shell.emit('while-backgrounded\r\n');
    await tester.pump(Duration.zero);
    expect(
      view.terminal.buffer.getText(),
      isNot(contains('while-backgrounded')),
    );

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(Duration.zero);
    expect(view.isSubscribed, isTrue);
    expect(session.hasViewers, isTrue);

    shell.emit('after-foreground\r\n');
    await tester.pump(Duration.zero);

    final text = view.terminal.buffer.getText();
    expect(RegExp('while-backgrounded').allMatches(text), hasLength(1));
    expect(RegExp('after-foreground').allMatches(text), hasLength(1));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(Duration.zero);
    await tester.runAsync(() => manager.closeWorkspace('w'));
  });
}
