import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/agent/application/agent_checkpoint_service.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_tool_detail.dart';
import 'package:aetherlink_flutter/features/agent/application/checkpoint_stats_provider.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/agent_llm_client.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/compaction/agent_microcompact.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_backend.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_models.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_event.dart';

import 'engine/agent_engine_test.dart' show InMemoryAgentEventStore, newTask;

class _FakeCheckpointBackend implements AgentCheckpointBackend {
  int inFlightSnapshots = 0;
  int maxConcurrentSnapshots = 0;
  int snapshotCallCount = 0;
  int previewCallCount = 0;

  Future<AgentCheckpointResult> Function({
    required String taskId,
    required Map<String, String> previous,
    List<String>? targetPaths,
    Set<String> alreadySnapshottedRepos,
    Future<void>? cancelSignal,
  })?
  onSnapshot;

  Future<CheckpointPreviewResult> Function({
    required Map<String, String> commits,
    required Map<String, List<String>> skippedFiles,
    Future<void>? cancelSignal,
  })?
  onPreview;

  Future<AgentRollbackResult> Function({
    required String taskId,
    required Map<String, String> commits,
    required Map<String, String> latestCommits,
    required Map<String, List<String>> skippedFiles,
    Map<String, List<String>>? selectedFilesByRepo,
  })?
  onRollback;

  final List<Map<String, Set<String>>> prunedKeepMaps = [];

  @override
  Future<AgentCheckpointResult> createCheckpoint({
    required String taskId,
    required String? workspaceId,
    Map<String, String> previous = const {},
    List<String>? targetPaths,
    Set<String> alreadySnapshottedRepos = const {},
    String? existingLedgerId,
    String? toolName,
    String? toolArgsJson,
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
          targetPaths: targetPaths,
          alreadySnapshottedRepos: alreadySnapshottedRepos,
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
  }) async {
    previewCallCount++;
    if (onPreview != null) {
      return onPreview!(
        commits: commits,
        skippedFiles: skippedFiles,
        cancelSignal: cancelSignal,
      );
    }
    return const CheckpointPreviewResult(files: []);
  }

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
    Map<String, List<String>>? selectedFilesByRepo,
    Future<void>? cancelSignal,
  }) async {
    if (onRollback != null) {
      return onRollback!(
        taskId: taskId,
        commits: commits,
        latestCommits: latestCommits,
        skippedFiles: skippedFiles,
        selectedFilesByRepo: selectedFilesByRepo,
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

AgentToolCallRequest _toolCall(String name, Map<String, Object?> args) =>
    AgentToolCallRequest(
      id: 'call-$name',
      name: name,
      argsJson: jsonEncode(args),
      argSummary: name,
    );

void main() {
  group('ToolCheckpointScope 与 isConcurrencySafe 解耦', () {
    test('浏览器/记忆/知识库/生图/设置/只读工具均返回 none（0 次 git exec）', () {
      for (final name in const [
        'read_file',
        'list_files',
        'search_files',
        'browser_open',
        'browser_click',
        'browser_input',
        'kb_manage',
        'search_memory',
        'generate_image',
        'generate_video',
        'toggle_provider',
        'pptx_snapshot',
        'pptx_check',
        'update_plan',
        'mcp_bridge',
      ]) {
        expect(
          resolveToolCheckpointScope(name, '{}').kind,
          ToolCheckpointScopeKind.none,
          reason: '$name 不应触发工作区快照',
        );
      }

      expect(
        resolveToolCheckpointScope(
          'pptx_edit',
          jsonEncode({'source': 'a.deck.json', 'dry_run': true}),
        ).kind,
        ToolCheckpointScopeKind.none,
      );
      expect(
        resolveToolCheckpointScope(
          'terminal_session',
          jsonEncode({'action': 'output', 'session_id': 's1'}),
        ).kind,
        ToolCheckpointScopeKind.none,
      );
      expect(
        resolveToolCheckpointScope(
          'spawn_subagent',
          jsonEncode({'type': 'explore', 'prompt': '查代码'}),
        ).kind,
        ToolCheckpointScopeKind.none,
      );
    });

    test('文件写工具返回 paths，终端与非只读子代理返回 allRepos', () {
      final writeScope = resolveToolCheckpointScope(
        'write',
        jsonEncode({'path': 'repo-a/lib/main.dart', 'content': 'x'}),
      );
      expect(writeScope.kind, ToolCheckpointScopeKind.paths);
      expect(writeScope.targetPaths, ['repo-a/lib/main.dart']);

      final moveScope = resolveToolCheckpointScope(
        'move',
        jsonEncode({
          'source_path': 'repo-a/a.txt',
          'destination_path': 'repo-b',
          'new_name': 'b.txt',
        }),
      );
      expect(moveScope.kind, ToolCheckpointScopeKind.paths);
      expect(moveScope.targetPaths.toSet(), {'repo-a/a.txt', 'repo-b/b.txt'});

      expect(
        resolveToolCheckpointScope(
          'terminal_execute',
          jsonEncode({'command': 'npm test'}),
        ).kind,
        ToolCheckpointScopeKind.allRepos,
      );
      expect(
        resolveToolCheckpointScope(
          'spawn_subagent',
          jsonEncode({'type': 'bash', 'prompt': '跑脚本'}),
        ).kind,
        ToolCheckpointScopeKind.allRepos,
      );
    });
  });

  group('Lazy-on-Mutation、跨仓按需补拍与跨轮基线解析', () {
    test('发消息落纯对话锚点（0 次 git exec），只读/非工作区工具全程不触发快照', () async {
      final store = InMemoryAgentEventStore();
      final backend = _FakeCheckpointBackend();
      final service = AgentCheckpointService(
        backend: backend,
        store: () => store,
        isRunning: (_) => false,
      );
      final task = newTask();

      final anchor = await service.checkpoint(task, '帮我逛个网页看看文档');
      expect(anchor, isNotNull);
      expect(anchor!.conversationOnly, isTrue);
      expect(anchor.commits, isEmpty);
      expect(backend.snapshotCallCount, 0);

      await service.ensureSnapshotForTool(
        task,
        _toolCall('browser_open', {'url': 'https://example.com'}),
        const ToolCheckpointScope.none(),
      );
      expect(backend.snapshotCallCount, 0);

      // 纯对话锚点预览也 0 次 git exec。
      final preview = await service.previewRollback(task, anchor);
      expect(preview.conversationOnly, isTrue);
      expect(preview.files, isEmpty);
      expect(backend.previewCallCount, 0);
    });

    test('单轮内先改仓 A 再改仓 B：逐步按需补拍并原位合并进同一检查点', () async {
      final store = InMemoryAgentEventStore();
      final backend = _FakeCheckpointBackend();
      final seenAlready = <Set<String>>[];
      backend.onSnapshot =
          ({
            required taskId,
            required previous,
            targetPaths,
            alreadySnapshottedRepos = const {},
            cancelSignal,
          }) async {
            seenAlready.add({...alreadySnapshottedRepos});
            if (targetPaths != null &&
                targetPaths.any((p) => p.startsWith('repo-a/'))) {
              if (alreadySnapshottedRepos.contains('/ws/repo-a')) {
                return const AgentCheckpointResult.ok({});
              }
              return const AgentCheckpointResult.ok(
                {'/ws/repo-a': 'sha-a1'},
                headCommits: {'/ws/repo-a': 'head-a1'},
              );
            }
            if (targetPaths != null &&
                targetPaths.any((p) => p.startsWith('repo-b/'))) {
              if (alreadySnapshottedRepos.contains('/ws/repo-b')) {
                return const AgentCheckpointResult.ok({});
              }
              return const AgentCheckpointResult.ok(
                {'/ws/repo-b': 'sha-b1'},
                headCommits: {'/ws/repo-b': 'head-b1'},
                skippedFiles: {
                  '/ws/repo-b': ['big.bin'],
                },
              );
            }
            return const AgentCheckpointResult.ok({});
          };

      final service = AgentCheckpointService(
        backend: backend,
        store: () => store,
        isRunning: (_) => false,
      );
      final task = newTask();
      await service.checkpoint(task, '先改 A 再改 B');

      await service.ensureSnapshotForTool(
        task,
        _toolCall('write', {'path': 'repo-a/a1.dart'}),
        const ToolCheckpointScope.paths(['repo-a/a1.dart']),
      );
      await service.ensureSnapshotForTool(
        task,
        _toolCall('write', {'path': 'repo-a/a2.dart'}),
        const ToolCheckpointScope.paths(['repo-a/a2.dart']),
      );
      await service.ensureSnapshotForTool(
        task,
        _toolCall('write', {'path': 'repo-b/b1.dart'}),
        const ToolCheckpointScope.paths(['repo-b/b1.dart']),
      );

      expect(seenAlready, [
        <String>{},
        {'/ws/repo-a'},
        {'/ws/repo-a'},
      ]);
      final ckpt = (await store.getEvents(
        task.id,
      )).whereType<CheckpointEvent>().single;
      expect(ckpt.conversationOnly, isFalse);
      expect(ckpt.commits, {'/ws/repo-a': 'sha-a1', '/ws/repo-b': 'sha-b1'});
      expect(ckpt.headCommits, {
        '/ws/repo-a': 'head-a1',
        '/ws/repo-b': 'head-b1',
      });
      expect(ckpt.skippedFiles, {
        '/ws/repo-b': ['big.bin'],
      });
    });

    test('跨轮基线解析：回滚第 2 轮不覆盖用户在第 1~2 轮间手改的仓 B；回滚第 1 轮向后取最早写前快照', () async {
      final at = DateTime.fromMillisecondsSinceEpoch(1700000000000);
      // 第 1 轮：纯对话未改文件（或只改了 A）；第 2 轮改了 A 和 B；第 3 轮只改了 A。
      final c1 = CheckpointEvent(
        id: 'ck-1',
        seq: 1,
        at: at,
        commits: const {},
        conversationOnly: true,
        label: '第1轮纯提问',
      );
      final c2 = CheckpointEvent(
        id: 'ck-2',
        seq: 5,
        at: at,
        commits: const {'/ws/a': 'a-before-2', '/ws/b': 'b-before-2'},
        headCommits: const {'/ws/a': 'ha-2', '/ws/b': 'hb-2'},
        label: '第2轮改 A 与 B',
      );
      final c3 = CheckpointEvent(
        id: 'ck-3',
        seq: 10,
        at: at,
        commits: const {'/ws/a': 'a-before-3'},
        headCommits: const {'/ws/a': 'ha-3'},
        label: '第3轮只改 A（期间用户手改了 B）',
      );
      final events = <AgentEvent>[c1, c2, c3];

      // 回滚到第 3 轮：仅回滚 A，绝不把 B 退回 b-before-2（保护用户手改 B）！
      final t3 = resolveEffectiveRollbackTargets(events, c3);
      expect(t3.commits, {'/ws/a': 'a-before-3'});
      expect(t3.commits.containsKey('/ws/b'), isFalse);

      // 回滚到第 2 轮：A 取 a-before-2（最早），B 取 b-before-2。
      final t2 = resolveEffectiveRollbackTargets(events, c2);
      expect(t2.commits, {'/ws/a': 'a-before-2', '/ws/b': 'b-before-2'});

      // 回滚到第 1 轮（本身 conversationOnly）：向后扫 [c1, 最新] 取最早写前快照！
      final t1 = resolveEffectiveRollbackTargets(events, c1);
      expect(t1.commits, {'/ws/a': 'a-before-2', '/ws/b': 'b-before-2'});
      expect(t1.headCommits, {'/ws/a': 'ha-2', '/ws/b': 'hb-2'});

      // 文件账本跨轮合并：按 seq 升序收集区间内全部 ledgerId。
      final l1 = CheckpointEvent(
        id: 'lk-1',
        seq: 1,
        at: at,
        commits: const {kFileLedgerRepoKey: 'ledger-1'},
      );
      final l2 = CheckpointEvent(
        id: 'lk-2',
        seq: 2,
        at: at,
        commits: const {kFileLedgerRepoKey: 'ledger-2'},
      );
      final lt1 = resolveEffectiveRollbackTargets([l1, l2], l1);
      expect(lt1.commits[kFileLedgerRepoKey], 'ledger-1,ledger-2');
      final lt2 = resolveEffectiveRollbackTargets([l1, l2], l2);
      expect(lt2.commits[kFileLedgerRepoKey], 'ledger-2');
    });

    test('previewRollback 精准检测 HEAD 偏移并报告 driftedRepos', () async {
      final store = InMemoryAgentEventStore();
      final backend = _FakeCheckpointBackend();
      backend.onPreview =
          ({required commits, required skippedFiles, cancelSignal}) async =>
              const CheckpointPreviewResult(
                files: [
                  RollbackFileChange(
                    path: 'a.dart',
                    kind: RollbackFileKind.modified,
                    repoRoot: '/ws/repo-a',
                    repoName: 'repo-a',
                  ),
                ],
                headCommits: {'/ws/repo-a': 'new-head', '/ws/repo-b': 'same-b'},
              );
      final service = AgentCheckpointService(
        backend: backend,
        store: () => store,
        isRunning: (_) => false,
      );
      final task = newTask();
      final ckpt = await store.appendCheckpoint(
        task.id,
        commits: const {'/ws/repo-a': 'c-a', '/ws/repo-b': 'c-b'},
        headCommits: const {'/ws/repo-a': 'old-head', '/ws/repo-b': 'same-b'},
        label: '检查点',
      );

      final preview = await service.previewRollback(task, ckpt);
      expect(preview.driftedRepos, ['repo-a']);
      expect(preview.files, hasLength(1));
    });

    test('选择性部分回滚 + 对话回滚（filesAndMessages）自动注入 modelNoteMarker', () async {
      final store = InMemoryAgentEventStore();
      final backend = _FakeCheckpointBackend();
      Map<String, List<String>>? receivedSelection;
      backend.onRollback =
          ({
            required taskId,
            required commits,
            required latestCommits,
            required skippedFiles,
            selectedFilesByRepo,
          }) async {
            receivedSelection = selectedFilesByRepo;
            return const AgentRollbackResult(
              safetyCommits: {'/ws/a': 'safe-a'},
              files: [
                RollbackFileChange(
                  path: 'only-this.dart',
                  kind: RollbackFileKind.modified,
                  repoRoot: '/ws/a',
                  repoName: 'a',
                ),
              ],
            );
          };
      final service = AgentCheckpointService(
        backend: backend,
        store: () => store,
        isRunning: (_) => false,
      );
      final task = newTask();
      final ckpt = await store.appendCheckpoint(
        task.id,
        commits: const {'/ws/a': 'c-a'},
        label: '锚点',
      );
      await store.appendUserMessage(task.id, '后续消息');

      await service.rollbackToCheckpoint(
        task,
        ckpt,
        mode: AgentRollbackMode.filesAndMessages,
        selectedFilesByRepo: const {
          '/ws/a': ['only-this.dart'],
        },
        isPartialFileSelection: true,
      );

      expect(receivedSelection, {
        '/ws/a': ['only-this.dart'],
      });
      final statuses = (await store.getEvents(
        task.id,
      )).whereType<StatusChangeEvent>().toList();
      final note = modelNoteOf(statuses.last.description);
      expect(note, isNotNull);
      expect(note, contains('选择性还原了部分工作区文件'));
    });
  });

  group('AgentCheckpointService 并发锁、代际与安全闭环', () {
    test('同任务并发触发按需补拍严格串行，消除 index.lock 冲突', () async {
      final store = InMemoryAgentEventStore();
      final backend = _FakeCheckpointBackend();
      final firstGate = Completer<void>();
      var seq = 0;
      backend.onSnapshot =
          ({
            required taskId,
            required previous,
            targetPaths,
            alreadySnapshottedRepos = const {},
            cancelSignal,
          }) async {
            final n = ++seq;
            if (n == 1) await firstGate.future;
            return AgentCheckpointResult.ok({'/ws/r$n': 'c-$n'});
          };
      final service = AgentCheckpointService(
        backend: backend,
        store: () => store,
        isRunning: (_) => false,
      );
      final task = newTask();
      await service.checkpoint(task, '第一轮');

      final f1 = service.ensureSnapshotForTool(
        task,
        _toolCall('write', {'path': 'r1/a.txt'}),
        const ToolCheckpointScope.paths(['r1/a.txt']),
      );
      final f2 = service.ensureSnapshotForTool(
        task,
        _toolCall('write', {'path': 'r2/b.txt'}),
        const ToolCheckpointScope.paths(['r2/b.txt']),
      );
      await Future<void>.delayed(Duration.zero);
      expect(backend.inFlightSnapshots, 1);
      expect(backend.snapshotCallCount, 1);

      firstGate.complete();
      await Future.wait([f1, f2]);
      expect(backend.snapshotCallCount, 2);
      expect(backend.maxConcurrentSnapshots, 1);

      final ckpt = (await store.getEvents(
        task.id,
      )).whereType<CheckpointEvent>().single;
      expect(ckpt.commits, {'/ws/r1': 'c-1', '/ws/r2': 'c-2'});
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
          ({
            required taskId,
            required previous,
            targetPaths,
            alreadySnapshottedRepos = const {},
            cancelSignal,
          }) async {
            cancelSignal?.then((_) => canceledSeen = true);
            await slowFinish.future;
            return const AgentCheckpointResult.ok({'/ws/a': 'stale-commit'});
          };

      await service.checkpoint(task, '即将被截断的消息');
      final slowOp = service.ensureSnapshotForTool(
        task,
        _toolCall('terminal_execute', {'command': 'echo hi'}),
        const ToolCheckpointScope.allRepos(),
      );
      await Future<void>.delayed(Duration.zero);

      final rollbackFuture = service.rollbackToCheckpoint(
        task,
        anchor,
        mode: AgentRollbackMode.messagesOnly,
      );
      await Future<void>.delayed(Duration.zero);
      expect(canceledSeen, isTrue);

      slowFinish.complete();
      await Future.wait([slowOp, rollbackFuture]);

      final ckpts = (await store.getEvents(
        task.id,
      )).whereType<CheckpointEvent>().toList();
      expect(ckpts.map((c) => c.commits['/ws/a']), ['anchor-1']);
    });

    test('ensureSnapshotForTool 超时时主动取消底层进程并阻断旧结果回写', () async {
      final store = InMemoryAgentEventStore();
      final backend = _FakeCheckpointBackend();
      var canceledSeen = false;
      final finish = Completer<void>();
      backend.onSnapshot =
          ({
            required taskId,
            required previous,
            targetPaths,
            alreadySnapshottedRepos = const {},
            cancelSignal,
          }) async {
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
      await service.ensureSnapshotForTool(
        task,
        _toolCall('terminal_execute', {'command': 'sleep 1'}),
        const ToolCheckpointScope.allRepos(),
      );
      expect(canceledSeen, isTrue);

      finish.complete();
      await Future<void>.delayed(const Duration(milliseconds: 10));

      final ckpts = (await store.getEvents(
        task.id,
      )).whereType<CheckpointEvent>().toList();
      expect(ckpts.single.commits, isEmpty);
      expect(ckpts.single.conversationOnly, isTrue);
    });

    test('多仓回滚部分失败时仍把 safetyCommits 落为恢复锚点再抛 StateError', () async {
      final store = InMemoryAgentEventStore();
      final backend = _FakeCheckpointBackend();
      backend.onRollback =
          ({
            required taskId,
            required commits,
            required latestCommits,
            required skippedFiles,
            selectedFilesByRepo,
          }) async {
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
          ({
            required taskId,
            required commits,
            required latestCommits,
            required skippedFiles,
            selectedFilesByRepo,
          }) async {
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

  group('computeCheckpointStats 单次倒序 O(E) 统计', () {
    test('准确统计序号、文件去重、消息数、各仓独立去重过期与有效文件快照标记', () {
      final at = DateTime.fromMillisecondsSinceEpoch(1700000000000);
      final events = <AgentEvent>[
        CheckpointEvent(
          id: 'ck-1',
          seq: 1,
          at: at,
          commits: const {},
          conversationOnly: true,
        ),
        UserMessageEvent(id: 'u-1', seq: 2, at: at, text: 'q1'),
        AssistantTextEvent(id: 'a-1', seq: 3, at: at, text: 'r1'),
        CheckpointEvent(
          id: 'ck-2',
          seq: 4,
          at: at,
          commits: const {'/ws/a': 'sha-0', '/ws/b': 'b-0'},
        ),
        ToolCallEvent(
          id: 'tc-1',
          seq: 5,
          at: at,
          toolName: 'write',
          argSummary: 'a.dart',
          state: AgentToolCallState.success,
          argsDetail: jsonEncode({'path': 'a.dart'}),
        ),
        ToolCallEvent(
          id: 'tc-2',
          seq: 6,
          at: at,
          toolName: 'edit',
          argSummary: 'a.dart',
          state: AgentToolCallState.success,
          argsDetail: jsonEncode({'path': 'a.dart'}),
        ),
        ToolCallEvent(
          id: 'tc-3',
          seq: 7,
          at: at,
          toolName: 'write',
          argSummary: 'b.dart',
          state: AgentToolCallState.success,
          argsDetail: jsonEncode({'path': 'b.dart'}),
        ),
        // 仅 repo-a 新增 kMaxCheckpointRefsPerTask 个不同 commit；repo-b 不变。
        for (var i = 1; i <= kMaxCheckpointRefsPerTask; i++)
          CheckpointEvent(
            id: 'ck-extra-$i',
            seq: 10 + i,
            at: at,
            commits: {'/ws/a': 'sha-$i'},
          ),
        CheckpointEvent(
          id: 'ck-last-conv',
          seq: 200,
          at: at,
          commits: const {},
          conversationOnly: true,
        ),
      ];

      final stats = computeCheckpointStats(events);
      expect(stats['ck-1']!.number, 1);
      expect(stats['ck-1']!.messageCount, 2);
      expect(stats['ck-1']!.fileCount, 2);
      expect(stats['ck-1']!.hasEffectiveFileSnapshot, isTrue);
      expect(stats['ck-1']!.isExpired, isFalse);

      expect(stats['ck-2']!.number, 2);
      expect(stats['ck-2']!.messageCount, 0);
      expect(stats['ck-2']!.fileCount, 2);
      expect(stats['ck-2']!.isExpired, isTrue); // repo-a 已有 50 个更新的不同 commit

      expect(stats['ck-last-conv']!.hasEffectiveFileSnapshot, isFalse);
      expect(stats['ck-last-conv']!.isExpired, isFalse);
    });
  });
}
