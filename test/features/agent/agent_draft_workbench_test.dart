import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/app/di/agent_terminal_access.dart';
import 'package:aetherlink_flutter/app/di/model_access.dart';
import 'package:aetherlink_flutter/app/di/workspace_access.dart';
import 'package:aetherlink_flutter/core/database/app_database.dart';
import 'package:aetherlink_flutter/core/database/database_provider.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_providers.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_profile.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_task.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/agent_home_page.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/event_stream/event_stream_page.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/workbench/workbench_page.dart';
import 'package:aetherlink_flutter/features/workspace/domain/workspace.dart';
import 'package:aetherlink_flutter/shared/widgets/sidebar_host.dart';

import '../workspace/fake_terminal_backend.dart';

const _profile = AgentProfile(
  id: 'p',
  name: '测试',
  emoji: 'T',
  systemPrompt: '',
  tools: {},
  workspaceId: 'old',
  workspaceName: '旧工作区',
);

AgentTask _task(
  String id, {
  AgentTaskStatus status = AgentTaskStatus.draft,
  String workspaceId = 'old',
  String workspaceName = '旧工作区',
}) => AgentTask(
  id: id,
  title: id,
  profileId: 'p',
  workspaceId: workspaceId,
  workspaceName: workspaceName,
  status: status,
  mode: AgentSessionMode.code,
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
);

Workspace _workspace(String id, String name) => Workspace(
  id: id,
  name: name,
  backendType: WorkspaceBackendType.localSaf,
  root: 'content://test/$id',
  lastOpenedAt: DateTime(2026),
);

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late WorkspaceSessionPoolManager manager;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    manager = WorkspaceSessionPoolManager();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        agentSessionPoolManagerProvider.overrideWithValue(manager),
        appCurrentModelProvider.overrideWith((ref) async => null),
        agentTasksProvider.overrideWithBuild((ref, notifier) => <AgentTask>[]),
        agentProfilesProvider.overrideWithBuild(
          (ref, notifier) => const [_profile],
        ),
        selectedAgentProfileIdProvider.overrideWithBuild(
          (ref, notifier) => 'p',
        ),
        selectedAgentTaskIdProvider.overrideWithBuild((ref, notifier) => null),
        for (final id in ['', 'old', 'new', 'other'])
          agentTerminalCapabilityProvider(
            id,
          ).overrideWithValue((canExec: true, unavailableReason: null)),
        recentWorkspacesViewProvider.overrideWithValue([
          _workspace('old', '旧工作区'),
          _workspace('new', '新工作区'),
          _workspace('other', '其他工作区'),
        ]),
      ],
    );
  });

  tearDown(() async {
    for (final id in ['old', 'new', 'other']) {
      await manager.closeWorkspace(id);
    }
    container.dispose();
    await db.close();
  });

  AgentTask taskOf(String id) =>
      container.read(agentTasksProvider).firstWhere((t) => t.id == id);

  group('页面', () {
    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 24; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Future<void> openHome(WidgetTester tester, {AgentTask? selected}) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(400, 800);
      addTearDown(tester.view.reset);
      if (selected != null) {
        await tester.runAsync(
          () => container.read(agentTasksProvider.notifier).apply(selected),
        );
        container
            .read(selectedAgentTaskIdProvider.notifier)
            .select(selected.id);
      }
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: AgentHomePage()),
        ),
      );
      await settle(tester);
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    }

    testWidgets('还没发消息的新话题也能左滑进工作台，再右滑回来', (tester) async {
      await openHome(tester, selected: _task('t'));
      expect(find.text('发送第一条消息开始任务'), findsOneWidget);

      await tester.dragFrom(const Offset(350, 250), const Offset(-300, 0));
      await settle(tester);
      expect(find.text('新建会话').hitTestable(), findsOneWidget);

      await tester.dragFrom(const Offset(60, 400), const Offset(310, 0));
      await settle(tester);
      expect(find.text('发送第一条消息开始任务').hitTestable(), findsOneWidget);
      await close(tester);
    });

    testWidgets('新话题空白页右滑仍然拉出侧栏', (tester) async {
      await openHome(tester, selected: _task('t'));
      await tester.dragFrom(const Offset(10, 250), const Offset(330, 0));
      await settle(tester);
      expect(
        SidebarScope.of(tester.element(find.text('发送第一条消息开始任务'))).isSidebarOpen,
        isTrue,
      );
      await close(tester);
    });

    testWidgets('停在工作台时删掉话题，回到空白页', (tester) async {
      await openHome(tester, selected: _task('t'));
      await tester.dragFrom(const Offset(350, 250), const Offset(-300, 0));
      await settle(tester);
      expect(find.byType(WorkbenchPage), findsOneWidget);
      container.read(selectedAgentTaskIdProvider.notifier).select(null);
      await tester.runAsync(
        () => container.read(agentTasksProvider.notifier).remove('t'),
      );
      await settle(tester);
      expect(find.byType(WorkbenchPage), findsNothing);
      expect(find.text('发送第一条消息开始任务').hitTestable(), findsOneWidget);
      await close(tester);
    });

    testWidgets('没有选中话题时没有工作台', (tester) async {
      await openHome(tester);
      await tester.dragFrom(const Offset(350, 250), const Offset(-300, 0));
      await settle(tester);
      expect(find.byType(WorkbenchPage), findsNothing);
      expect(find.text('发送第一条消息开始任务').hitTestable(), findsOneWidget);
      await close(tester);
    });

    testWidgets('输入到一半才建出话题，文字不丢；任务开始后左页换成事件流', (tester) async {
      await openHome(tester);
      await tester.enterText(find.byType(TextField).last, '写到一半');
      await tester.pump();
      final tasks = container.read(agentTasksProvider.notifier);
      await tester.runAsync(() => tasks.apply(_task('t')));
      container.read(selectedAgentTaskIdProvider.notifier).select('t');
      await settle(tester);
      expect(find.text('写到一半'), findsOneWidget);
      expect(find.byType(EventStreamPage), findsNothing);

      await tester.runAsync(
        () => tasks.apply(_task('t', status: AgentTaskStatus.done)),
      );
      await settle(tester);
      expect(find.byType(EventStreamPage).hitTestable(), findsOneWidget);
      expect(find.text('发送第一条消息开始任务'), findsNothing);
      await close(tester);
    });

    testWidgets('空白页显示的是话题自己绑定的工作区', (tester) async {
      await openHome(
        tester,
        selected: _task('t', workspaceId: 'other', workspaceName: '其他工作区'),
      );
      expect(find.text('其他工作区').hitTestable(), findsOneWidget);
      await close(tester);
    });
  });

  group('智能体换绑工作区', () {
    Future<void> rebind(String? id, String? name) => container
        .read(agentProfilesProvider.notifier)
        .upsert(_profile.copyWith(workspaceId: id, workspaceName: name));

    test('没开始的话题跟着换，已经开始的不动', () async {
      final tasks = container.read(agentTasksProvider.notifier);
      await tasks.apply(_task('draft'));
      await tasks.apply(_task('done', status: AgentTaskStatus.done));
      await rebind('new', '新工作区');
      expect(taskOf('draft').workspaceId, 'new');
      expect(taskOf('draft').workspaceName, '新工作区');
      expect((await db.agentDao.getTask('draft'))?.workspaceId, 'new');
      expect(taskOf('done').workspaceId, 'old');
    });

    test('未绑定时建的话题，绑定后跟着绑上；解绑也跟着解', () async {
      final tasks = container.read(agentTasksProvider.notifier);
      await rebind(null, null);
      await tasks.apply(
        _task('draft', workspaceId: '', workspaceName: '未绑定工作区'),
      );
      await rebind('new', '新工作区');
      expect(taskOf('draft').workspaceId, 'new');
      await rebind(null, null);
      expect(taskOf('draft').workspaceId, '');
      expect(taskOf('draft').workspaceName, '未绑定工作区');
    });

    test('单独给话题换过工作区的，不被智能体设置覆盖', () async {
      await container
          .read(agentTasksProvider.notifier)
          .apply(_task('draft', workspaceId: 'other', workspaceName: '其他工作区'));
      await rebind('new', '新工作区');
      expect(taskOf('draft').workspaceId, 'other');
    });

    test('终端里还有东西在跑时不强行关掉，话题留在原工作区', () async {
      await container.read(agentTasksProvider.notifier).apply(_task('draft'));
      final session = await manager
          .poolFor(FakeTerminalBackend(), workspaceId: 'old', taskId: 'draft')
          .create(owner: SessionOwner.user);
      session.writeUserInput('still typing');
      await rebind('new', '新工作区');
      expect(taskOf('draft').workspaceId, 'old');
      expect(session.alive, isTrue);
      expect(container.read(agentProfilesProvider).single.workspaceId, 'new');
    });

    test('只改名称等其他设置时不碰话题', () async {
      final tasks = container.read(agentTasksProvider.notifier);
      await tasks.apply(_task('draft'));
      final before = taskOf('draft');
      await container
          .read(agentProfilesProvider.notifier)
          .upsert(_profile.copyWith(name: '改名'));
      expect(taskOf('draft'), same(before));
    });
  });
}
