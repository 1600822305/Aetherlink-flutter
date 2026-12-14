import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/app/di/agent_checkpoint_access.dart'
    show agentCheckpointStorageManagerProvider;
import 'package:aetherlink_flutter/features/agent/application/agent_checkpoint_storage_provider.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_backend.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_models.dart';

class _FakeManager implements AgentCheckpointStorageManager {
  CheckpointStorageSnapshot? cache;
  CheckpointStorageSnapshot? written;
  final gitCalls = <String>[];
  final gitGates = <String, Completer<CheckpointGitUsage>>{};
  List<CheckpointStorageWorkspace> workspaces = const [];

  @override
  Future<List<CheckpointStorageWorkspace>> listWorkspaces() async => workspaces;

  @override
  Future<CheckpointLedgerUsage> measureLedger(String workspaceId) async =>
      const CheckpointLedgerUsage(ledgerCount: 1, objectCount: 2, bytes: 100);

  @override
  Future<CheckpointGitUsage> measureGit(
    String workspaceId, {
    bool deep = false,
  }) {
    gitCalls.add(workspaceId);
    final gate = gitGates[workspaceId];
    return gate != null
        ? gate.future
        : Future.value(const CheckpointGitUsage(refCount: 1, indexBytes: 10));
  }

  @override
  Future<CheckpointStorageSnapshot?> readCache() async => cache;

  @override
  Future<void> writeCache(CheckpointStorageSnapshot snapshot) async =>
      written = snapshot;

  @override
  Future<void> clearWorkspace(String workspaceId) async {}

  @override
  Future<void> clearAll() async {}
}

void main() {
  late _FakeManager fake;
  late ProviderContainer container;

  setUp(() {
    fake = _FakeManager();
    container = ProviderContainer(
      overrides: [
        agentCheckpointStorageManagerProvider.overrideWithValue(fake),
      ],
    );
  });
  tearDown(() => container.dispose());

  CheckpointStorageState read() =>
      container.read(agentCheckpointStorageControllerProvider);
  AgentCheckpointStorageController ctrl() =>
      container.read(agentCheckpointStorageControllerProvider.notifier);
  CheckpointStorageEntry entry(String id) =>
      read().entries.firstWhere((e) => e.summary.workspaceId == id);

  test('刷新前先展示上次缓存', () async {
    fake.cache = CheckpointStorageSnapshot(
      measuredAt: DateTime(2026, 12, 15),
      summaries: const [
        CheckpointStorageSummary(
          workspaceId: 'a',
          workspaceName: 'A',
          canExec: true,
          gitRefCount: 9,
          gitIndexBytes: 900,
        ),
      ],
    );
    read();
    await pumpEventQueue();
    expect(read().loaded, isTrue);
    expect(read().totalBytes, 900);
    expect(read().measuredAt, DateTime(2026, 12, 15));
  });

  test('并行回填：慢工作区不挡其他，离线远程跳过，SAF 不跑 Git', () async {
    fake.workspaces = const [
      CheckpointStorageWorkspace(id: 'slow', name: '慢', canExec: true),
      CheckpointStorageWorkspace(id: 'fast', name: '快', canExec: true),
      CheckpointStorageWorkspace(
        id: 'ssh',
        name: '远程',
        canExec: true,
        isRemote: true,
        connected: false,
      ),
      CheckpointStorageWorkspace(id: 'saf', name: 'SAF', canExec: false),
    ];
    final gate = fake.gitGates['slow'] = Completer();

    final done = ctrl().refresh();
    await pumpEventQueue();

    expect(read().refreshing, isTrue);
    expect(entry('slow').gitMeasuring, isTrue);
    expect(entry('fast').gitMeasuring, isFalse);
    expect(entry('fast').summary.gitRefCount, 1);
    expect(entry('ssh').offline, isTrue);
    expect(entry('ssh').gitMeasuring, isFalse);
    expect(entry('saf').gitMeasuring, isFalse);
    for (final id in ['slow', 'fast', 'ssh', 'saf']) {
      expect(entry(id).summary.ledgerBytes, 100, reason: id);
    }
    expect(fake.gitCalls, isNot(contains('ssh')));
    expect(fake.gitCalls, isNot(contains('saf')));

    gate.complete(const CheckpointGitUsage(refCount: 4, indexBytes: 40));
    await done;

    expect(read().refreshing, isFalse);
    expect(entry('slow').summary.gitRefCount, 4);
    expect(read().measuredAt, isNotNull);
    expect(fake.written!.summaries, hasLength(4));
  });

  test('离线卡片点按统计后连接并回填', () async {
    fake.workspaces = const [
      CheckpointStorageWorkspace(
        id: 'ssh',
        name: '远程',
        canExec: true,
        isRemote: true,
        connected: false,
      ),
    ];
    await ctrl().refresh();
    expect(fake.gitCalls, isEmpty);

    await ctrl().measureWorkspace('ssh');
    expect(fake.gitCalls, ['ssh']);
    expect(entry('ssh').offline, isFalse);
    expect(entry('ssh').summary.gitRefCount, 1);
  });
}
