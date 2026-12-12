import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/app/di/agent_terminal_access.dart';
import 'package:aetherlink_flutter/app/di/workspace_access.dart';
import 'package:aetherlink_flutter/core/database/app_database.dart';
import 'package:aetherlink_flutter/core/database/database_provider.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_providers.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_task_runner.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_profile.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_task.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/sidebar/tabs/agent_topic_tab.dart';
import 'package:aetherlink_flutter/features/workspace/domain/workspace.dart';

import '../workspace/fake_terminal_backend.dart';

const _profile = AgentProfile(
  id: 'p',
  name: '测试',
  emoji: '',
  systemPrompt: '',
  tools: {},
);

class _Manager extends WorkspaceSessionPoolManager {
  Completer<void>? gate;
  final resumed = <(String, String)>[];

  @override
  Future<void> releaseTask(
    String taskId,
    String workspaceId, {
    required bool deleting,
    Map<String, String> confirmedExecutions = const {},
  }) async {
    if (!deleting && gate != null) await gate!.future;
    await super.releaseTask(
      taskId,
      workspaceId,
      deleting: deleting,
      confirmedExecutions: confirmedExecutions,
    );
  }

  @override
  void resumeTask(String taskId, String workspaceId) {
    resumed.add((taskId, workspaceId));
    super.resumeTask(taskId, workspaceId);
  }
}

AgentTask _task(String id, {String parent = '', String profile = 'p'}) =>
    AgentTask(
      id: id,
      title: id,
      parentTaskId: parent,
      profileId: profile,
      workspaceId: 'old',
      workspaceName: '旧工作区',
      status: AgentTaskStatus.paused,
      mode: AgentSessionMode.code,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late AgentTasks tasks;
  late _Manager manager;
  late FakeTerminalBackend backend;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    manager = _Manager();
    backend = FakeTerminalBackend();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        agentSessionPoolManagerProvider.overrideWithValue(manager),
        agentTasksProvider.overrideWithBuild((ref, notifier) => <AgentTask>[]),
        agentProfilesProvider.overrideWithBuild(
          (ref, notifier) => const [_profile],
        ),
        selectedAgentProfileIdProvider.overrideWithValue('p'),
        selectedAgentTaskIdProvider.overrideWithValue('a'),
        recentWorkspacesViewProvider.overrideWithValue([
          Workspace(
            id: 'new',
            name: '新工作区',
            backendType: WorkspaceBackendType.localSaf,
            root: 'content://test/new',
            lastOpenedAt: DateTime(2026),
          ),
        ]),
      ],
    );
    tasks = container.read(agentTasksProvider.notifier);
    await tasks.apply(_task('a'));
  });

  tearDown(() async {
    await manager.closeWorkspace('old');
    await manager.closeWorkspace('new');
    container.dispose();
    await db.close();
  });

  Future<PooledWorkspaceSession> create(String taskId, {bool manual = false}) =>
      manager
          .poolFor(backend, workspaceId: 'old', taskId: taskId)
          .create(owner: manual ? SessionOwner.user : SessionOwner.ai);

  Future<void> rebind(Future<bool> Function(List<String>) confirm) =>
      tasks.updateWorkspace(
        'a',
        'new',
        '新工作区',
        expectedWorkspaceId: 'old',
        confirmStop: confirm,
      );

  Future<void> expectBinding(String workspaceId) async {
    expect(
      container
          .read(agentTasksProvider)
          .firstWhere((t) => t.id == 'a')
          .workspaceId,
      workspaceId,
    );
    expect((await db.agentDao.getTask('a'))?.workspaceId, workspaceId);
  }

  test('已暂停话题改绑先确认所有受影响终端，取消不关闭，确认后只关闭本话题', () async {
    final running = await create('a');
    final manual = await create('a', manual: true);
    final other = await create('b');
    manual.writeUserInput('unfinished command');
    await running.exec(
      'make',
      background: true,
      invocation: (workspaceId: 'old', taskId: 'a', eventId: 'e'),
    );
    await rebind((commands) async {
      expect(commands, hasLength(2));
      expect(commands, contains(contains('make')));
      expect(commands, contains(contains(manual.id)));
      expect(commands.join(), isNot(contains('unfinished command')));
      return false;
    });
    await expectBinding('old');
    expect(running.alive && manual.alive, isTrue);
    expect(manager.resumed, isEmpty);
    await rebind((_) async => true);
    await expectBinding('new');
    expect(running.alive || manual.alive, isFalse);
    expect(other.alive, isTrue);
    expect(manager.resumed, [('a', 'new')]);
    await expectLater(
      tasks.apply(_task('a')),
      throwsA(isA<WorkspaceSessionException>()),
    );
    await expectBinding('new');
  });

  testWidgets('侧栏切换工作区列出本话题的后台命令，取消后保留绑定', (tester) async {
    final session = await tester.runAsync(() => create('a'));
    await session!.exec(
      'make',
      background: true,
      invocation: (taskId: 'a', workspaceId: 'old', eventId: 'e'),
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: AgentTopicTab())),
      ),
    );
    await tester.tap(find.byIcon(LucideIcons.moreVertical));
    await tester.pumpAndSettle();
    await tester.tap(find.text('切换工作区'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('新工作区'));
    await tester.pumpAndSettle();
    expect(find.textContaining('make'), findsOneWidget);
    expect(find.text('关闭并切换'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('旧工作区'), findsOneWidget);
    expect(session.alive, isTrue);
    expect(manager.resumed, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('手动输入在确认期间有变化，旧确认不能关闭终端', () async {
    final manual = await create('a', manual: true);
    manual.writeUserInput('draft');
    await expectLater(
      rebind((_) async {
        manual.writeUserInput(' continued');
        return true;
      }),
      throwsA(isA<WorkspaceSessionException>()),
    );
    await expectBinding('old');
    expect(manual.alive, isTrue);
  });

  test('确认期间任务恢复执行，拒绝改绑且保留旧终端', () async {
    final session = await create('a');
    await session.exec(
      'make',
      background: true,
      invocation: (workspaceId: 'old', taskId: 'a', eventId: 'e'),
    );
    await expectLater(
      rebind((_) async {
        await tasks.apply(_task('a').copyWith(status: AgentTaskStatus.running));
        return true;
      }),
      throwsA(isA<WorkspaceSessionException>()),
    );
    await expectBinding('old');
    expect(session.alive, isTrue);
    expect(manager.resumed, isEmpty);
  });

  test('终止未确认时保留旧绑定并允许重试，改绑中拒绝重复改绑', () async {
    final gate = manager.gate = Completer<void>();
    final pending = rebind((_) async => true);
    await expectLater(
      rebind((_) async => true),
      throwsA(isA<WorkspaceSessionException>()),
    );
    gate.completeError(const WorkspaceSessionException('无法确认关闭'));
    await expectLater(pending, throwsA(isA<WorkspaceSessionException>()));
    await expectBinding('old');
    expect(manager.resumed, [('a', 'old')]);
    manager.gate = null;
    await rebind((_) async => true);
    await expectBinding('new');
  });

  test('提交准备期间拒绝改绑，改绑期间拒绝旧任务启动与写入消息', () async {
    final runner = container.read(agentTaskRunnerProvider.notifier);
    final switching = runner.switchMode(_task('a'), AgentSessionMode.ask);
    expect(runner.isPreparing('a'), isTrue);
    await expectLater(
      rebind((_) async => true),
      throwsA(isA<WorkspaceSessionException>()),
    );
    await switching;
    expect(runner.isPreparing('a'), isFalse);
    final gate = manager.gate = Completer<void>();
    final pending = rebind((_) async => true);
    await expectLater(
      runner.sendMessage(_task('a'), 'stale'),
      throwsA(isA<WorkspaceSessionException>()),
    );
    await expectLater(
      runner.resume(_task('a')),
      throwsA(isA<WorkspaceSessionException>()),
    );
    gate.complete();
    await pending;
    await expectBinding('new');
    await expectLater(
      runner.convertPlanToCode(_task('a')),
      throwsA(isA<WorkspaceSessionException>()),
    );
    expect(await db.agentDao.getEvents('a'), hasLength(1));
    expect(container.read(agentTaskRunnerProvider), isEmpty);
  });

  test('终端回收期间删除话题不会恢复旧绑定或重新插入任务', () async {
    final gate = manager.gate = Completer<void>();
    final pending = rebind((_) async => true);
    await tasks.remove('a');
    gate.complete();
    await expectLater(pending, throwsA(isA<WorkspaceSessionException>()));
    expect(manager.resumed, isEmpty);
    expect(container.read(agentTasksProvider), isEmpty);
    expect(await db.agentDao.getTask('a'), isNull);
  });

  test('删除父话题关闭父子终端并保留同智能体的其他话题', () async {
    await tasks.apply(_task('child', parent: 'a'));
    await tasks.apply(_task('b'));
    final main = await create('a');
    final child = await create('child', manual: true);
    final sibling = await create('b');
    await tasks.remove('a');
    expect(main.alive || child.alive, isFalse);
    expect(sibling.alive, isTrue);
    expect((await db.agentDao.getAllTasks()).map((t) => t.id), ['b']);
    await expectLater(
      tasks.apply(_task('late', parent: 'a')),
      throwsA(isA<WorkspaceSessionException>()),
    );
    expect(await db.agentDao.getTask('late'), isNull);
  });

  test('删除智能体经统一入口关闭全部话题终端，不影响同工作区其他智能体', () async {
    final profiles = container.read(agentProfilesProvider.notifier);
    await profiles.upsert(_profile);
    await tasks.apply(_task('child', parent: 'a'));
    await tasks.apply(_task('b'));
    await tasks.apply(_task('c', profile: 'other'));
    final main = await create('a');
    final child = await create('child');
    final another = await create('b', manual: true);
    final other = await create('c');
    await profiles.remove('p');
    expect(main.alive || child.alive || another.alive, isFalse);
    expect(other.alive, isTrue);
    expect((await db.agentDao.getAllTasks()).map((t) => t.id), ['c']);
    expect(await db.agentDao.getAllProfiles(), isEmpty);
  });
}
