import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/app/di/agent_checkpoint_access.dart'
    show agentCheckpointBackendProvider;
import 'package:aetherlink_flutter/features/agent/application/agent_providers.dart';
import 'package:aetherlink_flutter/features/agent/application/checkpoint_stats_provider.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/agent_event_store.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/agent_llm_client.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/agent_subagent.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/compaction/agent_microcompact.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_backend.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_models.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_event.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_task.dart';

/// 回滚范围：仅对话、仅工作区文件，或两者一起回到检查点。
enum AgentRollbackMode { messagesOnly, filesOnly, filesAndMessages }

/// 跨轮回滚基线解析结果（供预览、单文件 diff 与执行回滚共用）。
typedef EffectiveRollbackTargets = ({
  Map<String, String> commits,
  Map<String, String> headCommits,
  Map<String, List<String>> skippedFiles,
});

/// 跨轮回滚基线解析（方案 §4.3）：
/// 扫描区间 `[checkpoint.seq, 最新]` 内所有检查点，对每个曾被智能体触达过的仓库，
/// 取区间内**最早一次**写前快照作为回滚目标。
/// - 区间内从未触达过的仓库不会出现在结果中，绝不误覆盖用户本轮前在其他仓库的手改代码；
/// - 历史全量检查点已包含全部仓库，自动退化为直接使用 `checkpoint.commits`，完全向后兼容。
EffectiveRollbackTargets resolveEffectiveRollbackTargets(
  List<AgentEvent> events,
  CheckpointEvent checkpoint,
) {
  final ckpts = [
    for (final e in events)
      if (e is CheckpointEvent && e.seq >= checkpoint.seq) e,
  ]..sort((a, b) => a.seq.compareTo(b.seq));

  if (!ckpts.any((c) => c.id == checkpoint.id)) {
    ckpts
      ..add(checkpoint)
      ..sort((a, b) => a.seq.compareTo(b.seq));
  }

  final commits = <String, String>{};
  final headCommits = <String, String>{};
  final skippedFiles = <String, List<String>>{};
  final ledgerIds = <String>[];
  final seenLedgers = <String>{};

  for (final ckpt in ckpts) {
    for (final MapEntry(key: repo, value: sha) in ckpt.commits.entries) {
      if (sha.isEmpty) continue;
      if (repo == kFileLedgerRepoKey) {
        for (final id in sha.split(',')) {
          final trimmed = id.trim();
          if (trimmed.isNotEmpty && seenLedgers.add(trimmed)) {
            ledgerIds.add(trimmed);
          }
        }
        final skipped = ckpt.skippedFiles[repo];
        if (skipped != null && skipped.isNotEmpty) {
          skippedFiles[repo] = [
            ...?skippedFiles[repo],
            for (final s in skipped)
              if (!(skippedFiles[repo]?.contains(s) ?? false)) s,
          ];
        }
        continue;
      }
      if (commits.containsKey(repo)) continue;
      commits[repo] = sha;
      final head = ckpt.headCommits[repo];
      if (head != null && head.isNotEmpty) {
        headCommits[repo] = head;
      }
      final skipped = ckpt.skippedFiles[repo];
      if (skipped != null && skipped.isNotEmpty) {
        skippedFiles[repo] = List<String>.unmodifiable(skipped);
      }
    }
  }
  if (ledgerIds.isNotEmpty) {
    commits[kFileLedgerRepoKey] = ledgerIds.join(',');
  }

  return (
    commits: commits,
    headCommits: headCommits,
    skippedFiles: skippedFiles,
  );
}

/// 收集任务事件流中各仓库**最近一次**快照 commit（供快照 `previous` / 安全快照
/// `latestCommits` 最大化 `SAME` 树复用）。
Map<String, String> latestCheckpointCommitsByRepo(
  List<AgentEvent> events, {
  String? excludeEventId,
}) {
  final ckpts = [
    for (final e in events)
      if (e is CheckpointEvent && e.id != excludeEventId) e,
  ]..sort((a, b) => a.seq.compareTo(b.seq));

  final latest = <String, String>{};
  for (final ckpt in ckpts) {
    for (final MapEntry(key: repo, value: sha) in ckpt.commits.entries) {
      if (sha.isNotEmpty) latest[repo] = sha;
    }
  }
  return latest;
}

/// 任务检查点与回滚服务（阶段 2 Lazy-on-Mutation）：
/// - 发消息仅落轻量对话锚点（0 次 git exec）；
/// - 首次工作区写工具前按 [ToolCheckpointScope] 单仓/全仓按需补拍，同轮跨仓增量合并；
/// - 任务级串行锁 + 代际令牌 + 真取消，杜绝 index.lock 冲突与截断后幽灵回写；
/// - 跨轮回滚向后取区间最早写前快照，支持多仓/文件选择性回滚与部分回滚防幻觉提示。
class AgentCheckpointService {
  AgentCheckpointService({
    Ref? ref,
    AgentCheckpointBackend? backend,
    required AgentEventStore Function() store,
    required bool Function(String taskId) isRunning,
    List<String> Function(String parentTaskId)? runningChildrenOf,
    Future<void> Function(String childTaskId)? removeChildTask,
    Duration snapshotWaitTimeout = kSnapshotWaitTimeout,
  }) : assert(ref != null || backend != null),
       _ref = ref,
       _backendOverride = backend,
       _store = store,
       _isRunning = isRunning,
       _runningChildrenOf = runningChildrenOf,
       _removeChildTask = removeChildTask,
       _snapshotWaitTimeout = snapshotWaitTimeout;

  final Ref? _ref;
  final AgentCheckpointBackend? _backendOverride;
  final AgentEventStore Function() _store;
  final bool Function(String taskId) _isRunning;
  final List<String> Function(String parentTaskId)? _runningChildrenOf;
  final Future<void> Function(String childTaskId)? _removeChildTask;
  final Duration _snapshotWaitTimeout;

  AgentCheckpointBackend get _backend =>
      _backendOverride ?? _ref!.read(agentCheckpointBackendProvider);

  static const String kSafetyRollbackLabel = '回滚前自动快照';
  static const String kPartialRollbackSafetyLabel = '回滚中断前安全快照';

  /// 检查点不可用的提示每个任务只出一次（避免刷屏）。
  final Set<String> _hintShown = {};

  /// 仓库超限截断提示每个任务只出一次。
  final Set<String> _truncatedHintShown = {};

  /// 任务级串行锁链：同任务的快照/预览/回滚/清理严格互斥，消除 index.lock 冲突。
  final Map<String, Future<void>> _taskLocks = {};

  /// 代际令牌：回滚截断/超时取消/删任务时递增，屏蔽在途陈旧快照的幽灵回写。
  final Map<String, int> _generations = {};

  /// 当前在途快照的真取消信号（直连 backend.exec 的 cancelSignal 杀底层进程）。
  final Map<String, Completer<void>> _cancelSignals = {};

  /// 当前任务本轮的活跃检查点锚点（按需写前增量合并目标）。
  final Map<String, CheckpointEvent> _activeTurnAnchors = {};

  /// 正在补拍快照的检查点事件 id（同步镜像到响应式 Provider）。
  final Set<String> _filling = {};

  /// 等快照最多这么久；超时时主动取消底层进程并继续执行，不让任务卡死。
  static const Duration kSnapshotWaitTimeout = Duration(seconds: 45);

  bool isSnapshotting(String checkpointEventId) =>
      _filling.contains(checkpointEventId);

  void _markSnapshotting(String checkpointEventId) {
    if (_filling.add(checkpointEventId)) {
      _ref
          ?.read(agentSnapshottingCheckpointsProvider.notifier)
          .add(checkpointEventId);
    }
  }

  void _unmarkSnapshotting(String checkpointEventId) {
    if (_filling.remove(checkpointEventId)) {
      _ref
          ?.read(agentSnapshottingCheckpointsProvider.notifier)
          .remove(checkpointEventId);
    }
  }

  int _generationOf(String taskId) => _generations[taskId] ?? 0;

  int _bumpGenerationAndCancel(String taskId) {
    final next = _generationOf(taskId) + 1;
    _generations[taskId] = next;
    final sig = _cancelSignals.remove(taskId);
    if (sig != null && !sig.isCompleted) {
      sig.complete();
    }
    return next;
  }

  /// 取消任务在途快照并使代际失效（供强制终止/删任务联动）。
  void cancelTask(String taskId) {
    _bumpGenerationAndCancel(taskId);
  }

  Future<T> _serialized<T>(String taskId, Future<T> Function() op) {
    final prev = _taskLocks[taskId] ?? Future<void>.value();
    final next = prev.then((_) => op());
    _taskLocks[taskId] = next.then<void>((_) {}, onError: (_) {});
    return next;
  }

  /// 每条用户消息落地前仅落一条轻量对话锚点（`conversationOnly: true`，0 次 git exec）。
  /// 若本轮始终只读或只调非工作区工具，全程不启动 git；首次触发工作区写工具时
  /// 由 [ensureSnapshotForTool] 按目标仓库按需补拍并原位升级该锚点。
  Future<CheckpointEvent?> checkpoint(AgentTask task, String label) async {
    try {
      final anchor = await _store().appendCheckpoint(
        task.id,
        commits: const {},
        conversationOnly: true,
        label: label,
      );
      _activeTurnAnchors[task.id] = anchor;
      return anchor;
    } catch (e) {
      if (_hintShown.add(task.id)) {
        await _store().appendStatusChange(task.id, '检查点锚点创建失败：$e');
      }
      return null;
    }
  }

  /// 引擎执行本地工作区写工具或派发非只读子代理前调用：
  /// 按 [scope] 检查本轮当前锚点是否已覆盖目标仓库，仅对缺失仓库拍写前快照并合并。
  Future<void> ensureSnapshotForTool(
    AgentTask task,
    AgentToolCallRequest call,
    ToolCheckpointScope scope,
  ) async {
    if (scope.kind == ToolCheckpointScopeKind.none) return;
    final generation = _generationOf(task.id);
    final op = _serialized(
      task.id,
      () => _ensureSnapshotSerialized(task, call, scope, generation),
    );
    try {
      await op.timeout(_snapshotWaitTimeout);
    } on TimeoutException {
      // 主动终止底层 git 进程并推进代际，避免后台进程与后续写工具并发抢锁或幽灵回写。
      _bumpGenerationAndCancel(task.id);
      try {
        await _store().appendStatusChange(
          task.id,
          '检查点快照超过 ${_snapshotWaitTimeout.inSeconds} 秒未完成，已中止快照并继续执行'
          '（本次未纳入文件快照，仍可回滚对话）',
        );
      } catch (_) {}
    } catch (_) {
      // 快照失败已在内部降级提示，不阻断工具执行。
    }
  }

  Future<void> _ensureSnapshotSerialized(
    AgentTask task,
    AgentToolCallRequest call,
    ToolCheckpointScope scope,
    int generation,
  ) async {
    if (generation != _generationOf(task.id)) return;
    final events = await _store().getCheckpointContext(
      task.id,
      activeAnchorId: _activeTurnAnchors[task.id]?.id,
    );
    if (generation != _generationOf(task.id)) return;

    final anchor = await _findOrCreateTurnAnchor(task, events);
    if (anchor == null || generation != _generationOf(task.id)) return;

    // 兼容旧单仓空键全量快照：已拍全量无需重复补拍。
    if (anchor.commits.containsKey('')) return;

    final alreadySnapshotted = {
      for (final root in anchor.commits.keys)
        if (root.isNotEmpty && root != kFileLedgerRepoKey) root,
    };

    final cancel = Completer<void>();
    _cancelSignals[task.id] = cancel;
    // 命中 alreadySnapshotted 时后端 0 次 exec 毫秒返回，延迟 80ms 再通知 UI
    // 进入「快照中」，避免同轮连续编辑已拍仓库时时间线卡片闪烁重建。
    final uiTimer = Timer(
      const Duration(milliseconds: 80),
      () => _markSnapshotting(anchor.id),
    );
    try {
      final previous = latestCheckpointCommitsByRepo(
        events,
        excludeEventId: anchor.id,
      );
      final result = await _backend.createCheckpoint(
        taskId: task.id,
        workspaceId: task.workspaceId.isEmpty ? null : task.workspaceId,
        previous: previous,
        targetPaths: scope.kind == ToolCheckpointScopeKind.paths
            ? scope.targetPaths
            : null,
        alreadySnapshottedRepos: alreadySnapshotted,
        existingLedgerId: anchor.commits[kFileLedgerRepoKey],
        toolName: call.name,
        toolArgsJson: call.argsJson,
        cancelSignal: cancel.future,
      );
      if (generation != _generationOf(task.id)) return;

      if (result.commits != null) {
        if (result.commits!.isNotEmpty) {
          final mergedCommits = {...anchor.commits, ...result.commits!};
          final mergedHeads = {...anchor.headCommits, ...result.headCommits};
          final mergedSkipped = <String, List<String>>{
            ...anchor.skippedFiles,
            ...result.skippedFiles,
          };
          final updated = await _store().updateCheckpoint(
            task.id,
            anchor,
            commits: mergedCommits,
            headCommits: mergedHeads,
            skippedFiles: mergedSkipped,
            conversationOnly: false,
          );
          _activeTurnAnchors[task.id] = updated;
        }
        if (result.reposTruncated && _truncatedHintShown.add(task.id)) {
          await _store().appendStatusChange(
            task.id,
            '工作区 git 仓库数超过上限，部分仓库未能纳入文件检查点保护',
          );
        }
        return;
      }

      if (result.unavailableReason != null && _hintShown.add(task.id)) {
        await _store().appendStatusChange(
          task.id,
          '文件检查点不可用：${result.unavailableReason}（仍支持回滚对话）',
        );
      }
    } catch (e) {
      if (generation != _generationOf(task.id)) return;
      if (_hintShown.add(task.id)) {
        await _store().appendStatusChange(task.id, '文件检查点创建失败：$e（仍支持回滚对话）');
      }
    } finally {
      uiTimer.cancel();
      _unmarkSnapshotting(anchor.id);
      if (identical(_cancelSignals[task.id], cancel)) {
        _cancelSignals.remove(task.id);
      }
    }
  }

  bool _isSafetySnapshot(CheckpointEvent e) =>
      e.label == kSafetyRollbackLabel || e.label == kPartialRollbackSafetyLabel;

  Future<CheckpointEvent?> _findOrCreateTurnAnchor(
    AgentTask task,
    List<AgentEvent> events,
  ) async {
    final cached = _activeTurnAnchors[task.id];
    if (cached != null) {
      final fresh = events
          .whereType<CheckpointEvent>()
          .where((e) => e.id == cached.id)
          .firstOrNull;
      if (fresh != null) {
        _activeTurnAnchors[task.id] = fresh;
        return fresh;
      }
      _activeTurnAnchors.remove(task.id);
    }

    // App 重启续跑兜底：取最后一条用户消息之前最近一条常规检查点锚点。
    final ordered = [...events]..sort((a, b) => a.seq.compareTo(b.seq));
    final lastUserIdx = ordered.lastIndexWhere((e) => e is UserMessageEvent);
    final scanEnd = lastUserIdx >= 0 ? lastUserIdx : ordered.length - 1;
    for (var i = scanEnd; i >= 0; i--) {
      final e = ordered[i];
      if (e is CheckpointEvent && !_isSafetySnapshot(e)) {
        _activeTurnAnchors[task.id] = e;
        return e;
      }
      if (i < scanEnd && e is UserMessageEvent) break;
    }

    final created = await _store().appendCheckpoint(
      task.id,
      commits: const {},
      conversationOnly: true,
      label: task.title,
    );
    _activeTurnAnchors[task.id] = created;
    return created;
  }

  List<String> _findRunningChildren(String parentTaskId) {
    final override = _runningChildrenOf;
    if (override != null) return override(parentTaskId);
    final ref = _ref;
    if (ref == null) return const [];
    return [
      for (final t in ref.read(agentTasksProvider))
        if (t.parentTaskId == parentTaskId && _isRunning(t.id)) t.id,
    ];
  }

  /// 回滚到检查点：仅限非运行态；先终止在途快照并进入同任务串行队列。
  /// 支持多仓/单文件选择性回滚；若工作区还原阶段部分失败，仍将已拍好的安全快照落库。
  Future<AgentRollbackResult?> rollbackToCheckpoint(
    AgentTask task,
    CheckpointEvent checkpoint, {
    AgentRollbackMode mode = AgentRollbackMode.filesAndMessages,
    Map<String, List<String>>? selectedFilesByRepo,
    bool isPartialFileSelection = false,
    Future<void>? cancelSignal,
  }) async {
    if (_isRunning(task.id)) {
      throw StateError('任务正在运行，先暂停/终止后再回滚');
    }
    if (_findRunningChildren(task.id).isNotEmpty) {
      throw StateError('有后台子代理仍在运行，先终止后再回滚');
    }

    // 立即终止在途快照并推进代际，阻断旧快照结果在截断后幽灵回写。
    _bumpGenerationAndCancel(task.id);

    return _serialized(task.id, () async {
      final workspaceId = task.workspaceId.isEmpty ? null : task.workspaceId;
      final eventsBefore = await _store().getEvents(task.id);
      final targets = resolveEffectiveRollbackTargets(eventsBefore, checkpoint);
      final latestCommits = latestCheckpointCommitsByRepo(eventsBefore);

      if (mode == AgentRollbackMode.filesOnly && targets.commits.isEmpty) {
        throw StateError('该检查点之后没有工作区文件快照，仅支持回滚对话');
      }

      final effectiveMode =
          targets.commits.isEmpty && mode == AgentRollbackMode.filesAndMessages
          ? AgentRollbackMode.messagesOnly
          : mode;

      AgentRollbackResult? result;
      if (effectiveMode != AgentRollbackMode.messagesOnly) {
        try {
          result = await _backend.rollback(
            taskId: task.id,
            workspaceId: workspaceId,
            commits: targets.commits,
            latestCommits: latestCommits,
            skippedFiles: targets.skippedFiles,
            selectedFilesByRepo: selectedFilesByRepo,
            cancelSignal: cancelSignal,
          );
        } on CheckpointRollbackPartialFailure catch (e) {
          if (e.safetyCommits.isNotEmpty) {
            try {
              await _store().appendCheckpoint(
                task.id,
                commits: e.safetyCommits,
                label: kPartialRollbackSafetyLabel,
              );
              await _store().appendStatusChange(
                task.id,
                '${e.message}（已保存「$kPartialRollbackSafetyLabel」，可点击回滚恢复工作区）',
              );
            } catch (_) {}
          }
          throw StateError('${e.message}（已保存中断前安全快照，可在时间线点击回滚恢复）');
        }
      }

      if (effectiveMode != AgentRollbackMode.filesOnly) {
        final removed = [
          for (final e in eventsBefore)
            if (e.seq > checkpoint.seq) e,
        ];
        final survivors = [
          for (final e in eventsBefore)
            if (e.seq <= checkpoint.seq) e,
        ];
        await _store().truncateEventsAfter(task.id, checkpoint.seq);
        _activeTurnAnchors.remove(task.id);
        await _cleanupTruncatedEvents(removed);
        await _pruneTruncatedRefs(
          taskId: task.id,
          workspaceId: workspaceId,
          survivors: survivors,
          removed: removed,
          safetyCommits: result?.safetyCommits ?? const {},
        );
      }

      if (result != null && result.safetyCommits.isNotEmpty) {
        await _store().appendCheckpoint(
          task.id,
          commits: result.safetyCommits,
          headCommits: result.headCommits,
          label: kSafetyRollbackLabel,
        );
      }

      final ckpt = _checkpointSummary(targets.commits);
      final fileNames = result == null
          ? ''
          : result.files.take(8).map((f) => f.path).join('、');
      final partialHint = isPartialFileSelection
          ? '\n${modelNoteMarker('用户把对话回滚到了更早的检查点，并只选择性还原了部分工作区文件${result == null || result.files.isEmpty ? '' : '（已还原：$fileNames${result.files.length > 8 ? ' 等' : ''}）'}，其余未勾选的文件仍保留回滚前的改动（可能包含被删对话里做过的修改）。继续之前先重新读取相关文件确认当前内容，不要凭记忆假设文件状态。')}'
          : '';

      await _store().appendStatusChange(task.id, switch (effectiveMode) {
        AgentRollbackMode.messagesOnly =>
          targets.commits.isEmpty
              ? '已回滚对话到检查点（该区间未修改工作区文件）'
              : '已回滚对话到检查点 $ckpt（工作区文件未变）\n'
                    '${modelNoteMarker('用户把对话回滚到了更早的检查点，之后的对话已删除，但工作区文件保持回滚前的样子，可能包含那段被删对话里做过的修改。继续之前先重新读取相关文件确认当前内容，不要凭记忆假设文件状态。')}',
        AgentRollbackMode.filesOnly =>
          '已${isPartialFileSelection ? '选择性' : ''}回滚工作区到检查点 $ckpt'
              '${_fileSummary(result!.files)}'
              '（回滚前状态已保存为新检查点，可再回滚回来）\n'
              '${modelNoteMarker('用户把工作区文件${isPartialFileSelection ? '（部分）' : ''}还原到了检查点 $ckpt（对话保留）。上面对话里你做过的文件修改${result.files.isEmpty ? '' : '（涉及：$fileNames${result.files.length > 8 ? ' 等' : ''}）'}已经不在了，继续之前先重新读取相关文件，不要假设之前的修改还在。')}',
        AgentRollbackMode.filesAndMessages =>
          '已回滚对话与${isPartialFileSelection ? '部分' : ''}工作区到检查点 $ckpt'
              '${_fileSummary(result!.files)}'
              '（回滚前状态已保存为新检查点，可再回滚回来）$partialHint',
      });
      return result;
    });
  }

  Future<void> _pruneTruncatedRefs({
    required String taskId,
    required String? workspaceId,
    required List<AgentEvent> survivors,
    required List<AgentEvent> removed,
    required Map<String, String> safetyCommits,
  }) async {
    final removedCkpts = removed.whereType<CheckpointEvent>().toList();
    if (removedCkpts.isEmpty) return;

    final keepByRepo = <String, Set<String>>{};
    for (final ckpt in removedCkpts) {
      for (final root in ckpt.commits.keys) {
        if (root.isNotEmpty) keepByRepo.putIfAbsent(root, () => <String>{});
      }
    }
    if (keepByRepo.isEmpty) return;

    for (final ckpt in survivors.whereType<CheckpointEvent>()) {
      for (final MapEntry(key: root, value: sha) in ckpt.commits.entries) {
        if (root.isNotEmpty && sha.isNotEmpty) {
          (keepByRepo[root] ??= <String>{}).add(sha);
        }
      }
    }
    for (final MapEntry(key: root, value: sha) in safetyCommits.entries) {
      if (root.isNotEmpty && sha.isNotEmpty) {
        (keepByRepo[root] ??= <String>{}).add(sha);
      }
    }

    await _backend.pruneUnreferencedRefs(
      taskId: taskId,
      workspaceId: workspaceId,
      keepCommitsByRepo: keepByRepo,
    );
  }

  Future<void> _cleanupTruncatedEvents(List<AgentEvent> removed) async {
    final ref = _ref;
    final tasks = ref?.read(agentTasksProvider) ?? const <AgentTask>[];
    for (final e in removed.whereType<ToolCallEvent>()) {
      await deleteAgentOverflowFile(e.resultOverflowPath);
      await deleteAgentOverflowFile(e.imagePath);
      await deleteAgentOverflowFile(e.previewPath);
      final childId = subagentTaskIdFor(e.id);
      if (_isRunning(childId)) continue;
      if (_removeChildTask != null) {
        await _removeChildTask(childId);
        continue;
      }
      if (ref == null || !tasks.any((t) => t.id == childId)) continue;
      await ref.read(agentTasksProvider.notifier).remove(childId);
    }
  }

  /// 回滚预览：基于跨轮最早写前快照计算差异、HEAD 偏移与截断/跳过信息（不改状态）。
  Future<AgentRollbackPreview> previewRollback(
    AgentTask task,
    CheckpointEvent checkpoint, {
    Future<void>? cancelSignal,
  }) => _serialized(task.id, () async {
    final events = await _store().getEvents(task.id);
    final targets = resolveEffectiveRollbackTargets(events, checkpoint);
    if (targets.commits.isEmpty) {
      return const AgentRollbackPreview(files: [], conversationOnly: true);
    }
    final res = await _backend.previewRollback(
      workspaceId: task.workspaceId.isEmpty ? null : task.workspaceId,
      commits: targets.commits,
      skippedFiles: targets.skippedFiles,
      cancelSignal: cancelSignal,
    );
    final driftedRepos = <String>[];
    for (final MapEntry(key: repo, value: baseHead)
        in targets.headCommits.entries) {
      final currentHead = res.headCommits[repo];
      if (currentHead != null &&
          currentHead.isNotEmpty &&
          currentHead != baseHead) {
        driftedRepos.add(_repoDisplayName(repo));
      }
    }
    return AgentRollbackPreview(
      files: res.files,
      driftedRepos: driftedRepos,
      truncatedRepos: res.truncatedRepos,
      skippedFiles: targets.skippedFiles,
      conversationOnly: false,
    );
  });

  /// 预览面板里单文件的文本 diff（检查点 vs 当前工作区，含新增未跟踪文本预览）。
  Future<String> rollbackFileDiff(
    AgentTask task,
    CheckpointEvent checkpoint,
    RollbackFileChange file, {
    Future<void>? cancelSignal,
  }) async {
    final events = await _store().getEvents(task.id);
    final targets = resolveEffectiveRollbackTargets(events, checkpoint);
    return _backend.loadFileDiff(
      workspaceId: task.workspaceId.isEmpty ? null : task.workspaceId,
      commits: targets.commits,
      file: file,
      cancelSignal: cancelSignal,
    );
  }

  static String _repoDisplayName(String repoRoot) => repoRoot.contains('/')
      ? repoRoot.substring(repoRoot.lastIndexOf('/') + 1)
      : repoRoot;

  static String _fileSummary(List<RollbackFileChange> files) {
    if (files.isEmpty) return '';
    final names = files.take(5).map((f) => f.path.split('/').last).join('、');
    final more = files.length > 5 ? ' 等' : '';
    return '，还原 ${files.length} 个文件：$names$more';
  }

  static String _checkpointSummary(Map<String, String> commits) {
    if (commits.isEmpty) return '';
    final first = commits.values.firstOrNull ?? '';
    final short = first.length > 8 ? first.substring(0, 8) : first;
    return commits.length > 1 ? '$short 等 ${commits.length} 个仓库' : short;
  }
}
