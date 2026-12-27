import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/app/di/agent_workspace_access.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_providers.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_event.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_profile.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_task.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/workbench/workbench_diff_tab.dart';
import 'package:aetherlink_flutter/features/workspace/application/workspace_backend_provider.dart';
import 'package:aetherlink_flutter/features/workspace/application/workspace_store.dart';
import 'package:aetherlink_flutter/features/workspace/domain/workspace.dart';
import 'package:aetherlink_flutter/features/workspace/domain/workspace_backend.dart';

import '../../workspace/fake_terminal_backend.dart';

class _Backend extends FakeTerminalBackend {
  final List<(String, String?)> commands = [];

  @override
  Future<WorkspaceExecResult> exec(
    String command, {
    String? workingDirectory,
    Duration? timeout,
    Future<void>? cancelSignal,
    void Function(String chunk)? onOutput,
  }) async {
    commands.add((command, workingDirectory));
    return const WorkspaceExecResult(stdout: '', stderr: '', exitCode: 0);
  }
}

Workspace _workspace(String id) => Workspace(
  id: id,
  name: '工作区 $id',
  backendType: WorkspaceBackendType.prootLocal,
  root: '/$id',
  lastOpenedAt: DateTime(2026),
);

AgentTask _task(String workspaceId) => AgentTask(
  id: 't',
  profileId: 'p',
  title: 't',
  workspaceId: workspaceId,
  workspaceName: workspaceId,
  status: AgentTaskStatus.done,
  mode: AgentSessionMode.code,
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
);

void main() {
  late Map<String, _Backend> backends;

  Future<void> pumpDiff(WidgetTester tester, String taskWorkspaceId) async {
    backends = {'profile': _Backend(), 'topic': _Backend()};
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          agentProfilesProvider.overrideWithBuild(
            (ref, notifier) => const [
              AgentProfile(
                id: 'p',
                name: 'p',
                emoji: '',
                systemPrompt: '',
                tools: {},
                workspaceId: 'profile',
                workspaceName: '工作区 profile',
              ),
            ],
          ),
          agentTaskEventsProvider(
            't',
          ).overrideWith((ref) => Stream.value(const <AgentEvent>[])),
          workspaceStoreProvider.overrideWithBuild(
            (ref, notifier) async => [
              _workspace('profile'),
              _workspace('topic'),
            ],
          ),
          workspaceBackendProvider.overrideWith(
            (ref, workspace) => backends[workspace.id]!,
          ),
          agentWorkspaceChangesProvider.overrideWith(
            (ref, id) async => AgentChangesResult.ok(
              AgentChangesSnapshot(
                workspaceName: '工作区 $id',
                workspaceRoot: '/$id',
                repoCount: 1,
                changes: [
                  AgentFileChange(
                    relPath: 'main.dart',
                    absPath: '/$id/main.dart',
                    status: GitFileStatus.modified,
                    repoRoot: '/$id',
                    repoName: '$id',
                  ),
                ],
              ),
            ),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(body: WorkbenchDiffTab(task: _task(taskWorkspaceId))),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('话题单独换过工作区时，改动清单和还原都用话题的工作区', (tester) async {
    await pumpDiff(tester, 'topic');
    expect(find.textContaining('工作区 topic'), findsOneWidget);
    expect(find.textContaining('工作区 profile'), findsNothing);

    await tester.tap(find.byIcon(LucideIcons.undo2));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '还原'));
    await tester.pumpAndSettle();
    expect(backends['profile']!.commands, isEmpty);
    expect(backends['topic']!.commands.single.$1, contains('git checkout'));
    expect(backends['topic']!.commands.single.$2, '/topic');
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('话题没有自己的绑定时，沿用智能体的工作区', (tester) async {
    await pumpDiff(tester, '');
    expect(find.textContaining('工作区 profile'), findsOneWidget);
  });

  testWidgets('话题中途换工作区，清单跟着换', (tester) async {
    await pumpDiff(tester, 'profile');
    expect(find.textContaining('工作区 profile'), findsOneWidget);
    await pumpDiff(tester, 'topic');
    expect(find.textContaining('工作区 topic'), findsOneWidget);
  });
}
