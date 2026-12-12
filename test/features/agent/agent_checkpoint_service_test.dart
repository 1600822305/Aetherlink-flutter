import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/agent/application/agent_checkpoint_service.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_backend.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_models.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_event.dart';

import 'engine/agent_engine_test.dart' show InMemoryAgentEventStore, newTask;

class _FakeCheckpointBackend implements AgentCheckpointBackend {
  int inFlightSnapshots = 0;
  int maxConcurrentSnapshots = 0;
  int snapshotCallCount = 0;

  Future<AgentCheckpointResult> Function({
    required String taskId,
    required Map<String, String> previous,
    Future<void>? cancelSignal,
  })?
  onSnapshot;

  Future<AgentRollbackResult> Function({
    required String taskId,
    required Map<String, String> commits,
    required Map<String, String> latestCommits,
  })?
  onRollback;

  final List<Map<String, Set<String>>> prunedKeepMaps = [];

  @override
  Future<AgentCheckpointResult> createCheckpoint({
    required String taskId,
    required String? workspaceId,
    Map<String, String> previous = const {},
    Future<void>? cancelSignal,
  }) async {
    snapshotCallCount++;
    inFlightSnapshots++;
    if (inFlightSnapshots > maxConcurrentSnapshots) {
      maxConcurrentSnapshots = inFlightSnapshots;
    }
    try {
      if (onSnapshot != null) {
        return await onSnapshot!(
          taskId: taskId,
          previous: previous,
          cancelSignal: cancelSignal,
        );
      }
      return AgentCheckpointResult.ok({'/ws/a': 'commit-$snapshotCallCount'});
    } finally {
      inFlightSnapshots--;
    }
  }

  @override
  Future<CheckpointPreviewResult> previewRollback({
    required String? workspaceId,
    required Map<String, String> commits,
    Map<String, List<String>> skippedFiles = const {},
    Future<void>? cancelSignal,
  }) async => const CheckpointPreviewResult(files: []);

  @override
  Future<String> loadFileDiff({
    required String? workspaceId,
    required Map<String, String> commits,
    required RollbackFileChange file,
    Future<void>? cancelSignal,
  }) async => '';

  @override
  Future<AgentRollbackResult> rollback({
    required String taskId,
    required String? workspaceId,
    required Map<String, String> commits,
    Map<String, String> latestCommits = const {},
    Map<String, List<String>> skippedFiles = const {},
    Future<void>? cancelSignal,
  }) async {
    if (onRollback != null) {
      return onRollback!(
        taskId: taskId,
        commits: commits,
        latestCommits: latestCommits,
      );
    }
    return const AgentRollbackResult(
      safetyCommits: {'/ws/a': 'safety-1'},
      files: [],
    );
  }

  @override
  Future<void> pruneUnreferencedRefs({
    required String taskId,
    required String? workspaceId,
    required Map<String, Set<String>> keepCommitsByRepo,
    Future<void>? cancelSignal,
  }) async {
    prunedKeepMaps.add(keepCommitsByRepo);
  }

  @override
  Future<void> cleanupTasks({
    required String? workspaceId,
    required List<String> taskIds,
    Iterable<String> knownRepoRoots = const [],
    Future<void>? cancelSignal,
  }) async {}

  @override
  void invalidateCache([String? workspaceId]) {}
}

void main() {
  group('AgentCheckpointService 并发锁、代际与安全闭环', () {
    test('同任务连续触发 checkpoint 严格串行，消除 index.lock 冲突', () async {
      final store = InMemoryAgentEventStore();
      final backend = _FakeCheckpointBackend();
      final firstGate = Completer<void>();
      var seq = 0;
      backend.onSnapshot =
          ({required taskId, required previous, cancelSignal}) async {
            final n = ++seq;
            if (n == 1) await firstGate.future;
            return AgentCheckpointResult.ok({'/ws/a': 'c-$n'});
          };
      final service = AgentCheckpointService(
        backend: backend,
        store: () => store,
        isRunning: (_) => false,
      );
      final task = newTask();

      await service.checkpoint(task, '第一条');
      await service.checkpoint(task, '第二条');
      // 第一个仍在等待时，第二个不得并发进入后端。
      await Future<void>.delayed(Duration.zero);
      expect(backend.inFlightSnapshots, 1);
      expect(backend.snapshotCallCount, 1);

      firstGate.complete();
      await service.awaitPendingSnapshot(task.id);
      expect(backend.snapshotCallCount, 2);
      expect(backend.maxConcurrentSnapshots, 1);

      final ckpts = (await store.getEvents(
        task.id,
      )).whereType<CheckpointEvent>().toList();
      expect(ckpts, hasLength(2));
      expect(ckpts[0].commits['/ws/a'], 'c-1');
      expect(ckpts[1].commits['/ws/a'], 'c-2');
    });

    test('回滚截断触发代际递增 + 真取消，阻止在途旧快照幽灵回写', () async {
      final store = InMemoryAgentEventStore();
      final backend = _FakeCheckpointBackend();
      final service = AgentCheckpointService(
        backend: backend,
        store: () => store,
        isRunning: (_) => false,
      );
      final task = newTask();
      final anchor = await store.appendCheckpoint(
        task.id,
        commits: const {'/ws/a': 'anchor-1'},
        label: '锚点',
      );

      var canceledSeen = false;
      final slowFinish = Completer<void>();
      backend.onSnapshot =
          ({required taskId, required previous, cancelSignal}) async {
            cancelSignal?.then((_) => canceledSeen = true);
            await slowFinish.future;
            // 模拟旧进程忽略取消依然返回了结果。
            return const AgentCheckpointResult.ok({'/ws/a': 'stale-commit'});
          };

      await service.checkpoint(task, '即将被截断的消息');
      await Future<void>.delayed(Duration.zero);

      final rollbackFuture = service.rollbackToCheckpoint(
        task,
        anchor,
        mode: AgentRollbackMode.messagesOnly,
      );
      await Future<void>.delayed(Duration.zero);
      expect(canceledSeen, isTrue);

      slowFinish.complete();
      await rollbackFuture;

      final ckpts = (await store.getEvents(
        task.id,
      )).whereType<CheckpointEvent>().toList();
      // 旧占位检查点被截断删除，且 stale-commit 绝没有被幽灵回写回来。
      expect(ckpts.map((c) => c.commits['/ws/a']), ['anchor-1']);
    });

    test('awaitPendingSnapshot 超时时主动取消底层进程并阻断旧结果回写', () async {
      final store = InMemoryAgentEventStore();
      final backend = _FakeCheckpointBackend();
      var canceledSeen = false;
      final finish = Completer<void>();
      backend.onSnapshot =
          ({required taskId, required previous, cancelSignal}) async {
            cancelSignal?.then((_) => canceledSeen = true);
            await finish.future;
            return const AgentCheckpointResult.ok({'/ws/a': 'late-commit'});
          };
      final service = AgentCheckpointService(
        backend: backend,
        store: () => store,
        isRunning: (_) => false,
        snapshotWaitTimeout: const Duration(milliseconds: 30),
      );
      final task = newTask();

      await service.checkpoint(task, '慢快照');
      await service.awaitPendingSnapshot(task.id);
      expect(canceledSeen, isTrue);

      finish.complete();
      await Future<void>.delayed(const Duration(milliseconds: 10));

      final ckpts = (await store.getEvents(
        task.id,
      )).whereType<CheckpointEvent>().toList();
      expect(ckpts.single.commits, isEmpty);
    });

    test('多仓回滚部分失败时仍把 safetyCommits 落为恢复锚点再抛 StateError', () async {
      final store = InMemoryAgentEventStore();
      final backend = _FakeCheckpointBackend();
      backend.onRollback =
          ({required taskId, required commits, required latestCommits}) async {
            throw const CheckpointRollbackPartialFailure(
              message: '还原失败：（repo-b）disk full',
              safetyCommits: {'/ws/a': 'safe-a', '/ws/b': 'safe-b'},
            );
          };
      final service = AgentCheckpointService(
        backend: backend,
        store: () => store,
        isRunning: (_) => false,
      );
      final task = newTask();
      final anchor = await store.appendCheckpoint(
        task.id,
        commits: const {'/ws/a': 'old-a', '/ws/b': 'old-b'},
        label: '目标检查点',
      );

      await expectLater(
        () => service.rollbackToCheckpoint(task, anchor),
        throwsA(isA<StateError>()),
      );

      final ckpts = (await store.getEvents(
        task.id,
      )).whereType<CheckpointEvent>().toList();
      expect(ckpts, hasLength(2));
      expect(ckpts.last.label, '回滚中断前安全快照');
      expect(ckpts.last.commits, {'/ws/a': 'safe-a', '/ws/b': 'safe-b'});
    });

    test('截断对话后按存活白名单（含 safetyCommits）调用 pruneUnreferencedRefs', () async {
      final store = InMemoryAgentEventStore();
      final backend = _FakeCheckpointBackend();
      backend.onRollback =
          ({required taskId, required commits, required latestCommits}) async {
            return const AgentRollbackResult(
              safetyCommits: {'/ws/a': 'safe-a'},
              files: [],
            );
          };
      final service = AgentCheckpointService(
        backend: backend,
        store: () => store,
        isRunning: (_) => false,
      );
      final task = newTask();
      final c1 = await store.appendCheckpoint(
        task.id,
        commits: const {'/ws/a': 'keep-a1'},
        label: '检查点1',
      );
      await store.appendCheckpoint(
        task.id,
        commits: const {'/ws/a': 'orphan-a2', '/ws/b': 'orphan-b2'},
        label: '将被截断的检查点2',
      );

      await service.rollbackToCheckpoint(
        task,
        c1,
        mode: AgentRollbackMode.filesAndMessages,
      );

      expect(backend.prunedKeepMaps, hasLength(1));
      final keep = backend.prunedKeepMaps.single;
      expect(keep['/ws/a'], {'keep-a1', 'safe-a'});
      expect(keep['/ws/b'], isEmpty);
    });
  });
}
