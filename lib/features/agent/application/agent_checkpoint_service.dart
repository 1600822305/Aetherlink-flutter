import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/app/di/agent_checkpoint_access.dart'
    show agentCheckpointBackendProvider;
import 'package:aetherlink_flutter/features/agent/application/agent_providers.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/agent_event_store.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/agent_subagent.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/compaction/agent_microcompact.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_backend.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_models.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_event.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_task.dart';

/// 回滚范围：仅对话、仅工作区文件，或两者一起回到检查点。
enum AgentRollbackMode { messagesOnly, filesOnly, filesAndMessages }

/// 任务检查点与回滚：每条用户消息前落检查点、回滚预览/执行、
/// 任务级串行锁、代际令牌防幽灵回写、截断后白名单清理僵尸 ref。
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

  /// 检查点不可用的提示每个任务只出一次（避免每条消息刷屏）。
  final Set<String> _hintShown = {};

  /// 仓库超限截断提示每个任务只出一次。
  final Set<String> _truncatedHintShown = {};

  /// 任务级串行锁链：同任务的快照/预览/回滚/清理严格互斥，消除 index.lock 冲突。
  final Map<String, Future<void>> _taskLocks = {};

  /// 代际令牌：回滚截断/超时取消/删任务时递增，屏蔽在途陈旧快照的幽灵回写。
  final Map<String, int> _generations = {};

  /// 当前在途快照的真取消信号（直连 backend.exec 的 cancelSignal 杀底层进程）。
  final Map<String, Completer<void>> _cancelSignals = {};

  /// 进行中的后台快照 future（引擎在首次写操作前等待它落地）。
  final Map<String, Future<void>> _pendingFills = {};

  /// 正在补写快照的检查点事件 id（UI 据此区分「快照中」与「快照中断」）。
  final Set<String> _filling = {};

  /// 等快照最多这么久；超时时主动取消底层进程并继续执行，不让任务卡死。
  static const Duration kSnapshotWaitTimeout = Duration(seconds: 45);

  bool isSnapshotting(String checkpointEventId) =>
      _filling.contains(checkpointEventId);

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

  /// 引擎执行写操作 / 派发非只读子代理前调用：等本任务进行中的检查点快照落地。
  Future<void> awaitPendingSnapshot(String taskId) async {
    final pending = _pendingFills[taskId];
    if (pending == null) return;
    try {
      await pending.timeout(_snapshotWaitTimeout);
    } on TimeoutException {
      // 主动终止底层 git 进程并推进代际，避免后台进程与后续写工具并发抢锁或幽灵回写。
      _bumpGenerationAndCancel(taskId);
      try {
        await _store().appendStatusChange(
          taskId,
          '检查点快照超过 ${_snapshotWaitTimeout.inSeconds} 秒未完成，已中止快照并继续执行'
          '（这个检查点不可用）',
        );
      } catch (_) {}
    } catch (_) {
      // 快照失败已在补写里降级处理，这里不再阻断任务。
    }
  }

  /// 每条用户消息落地前先落空 commits 的占位检查点（毫秒级），耗时的批量
  /// git 快照挂进同任务串行队列后台补写。
  Future<void> checkpoint(AgentTask task, String label) async {
    final CheckpointEvent placeholder;
    try {
      placeholder = await _store().appendCheckpoint(
        task.id,
        commits: const {},
        label: label,
      );
    } catch (e) {
      if (_hintShown.add(task.id)) {
        await _store().appendStatusChange(task.id, '检查点创建失败：$e');
      }
      return;
    }
    final generation = _generationOf(task.id);
    _filling.add(placeholder.id);
    final fill =
        _serialized(
          task.id,
          () => _fillCheckpoint(task, placeholder, generation),
        ).whenComplete(() {
          _filling.remove(placeholder.id);
        });
    _pendingFills[task.id] = fill;
    unawaited(
      fill.whenComplete(() {
        if (identical(_pendingFills[task.id], fill)) {
          _pendingFills.remove(task.id);
        }
      }),
    );
  }

  /// 后台补写占位检查点的 git 快照结果（受代际令牌保护，绝不在截断后幽灵回写）。
  Future<void> _fillCheckpoint(
    AgentTask task,
    CheckpointEvent event,
    int generation,
  ) async {
    if (generation != _generationOf(task.id)) return;
    final cancel = Completer<void>();
    _cancelSignals[task.id] = cancel;
    try {
      var previous = const <String, String>{};
      try {
        previous =
            (await _store().getEvents(task.id))
                .whereType<CheckpointEvent>()
                .where((e) => e.id != event.id && e.commits.isNotEmpty)
                .lastOrNull
                ?.commits ??
            const {};
      } catch (_) {}
      if (generation != _generationOf(task.id)) return;

      final result = await _backend.createCheckpoint(
        taskId: task.id,
        workspaceId: task.workspaceId.isEmpty ? null : task.workspaceId,
        previous: previous,
        cancelSignal: cancel.future,
      );
      if (generation != _generationOf(task.id)) return;

      if (result.commits != null) {
        await _store().updateCheckpoint(
          task.id,
          event,
          commits: result.commits!,
        );
        if (result.reposTruncated && _truncatedHintShown.add(task.id)) {
          await _store().appendStatusChange(
            task.id,
            '工作区 git 仓库数超过上限，仅纳入前 ${result.commits!.length} 个仓库做检查点保护',
          );
        }
        return;
      }
      final hint = _hintShown.add(task.id)
          ? '检查点不可用：${result.unavailableReason}'
          : null;
      await _degradeCheckpoint(task.id, event, hint, generation);
    } catch (e) {
      if (generation != _generationOf(task.id)) return;
      final hint = _hintShown.add(task.id) ? '检查点创建失败：$e' : null;
      await _degradeCheckpoint(task.id, event, hint, generation);
    } finally {
      if (identical(_cancelSignals[task.id], cancel)) {
        _cancelSignals.remove(task.id);
      }
    }
  }

  /// 占位检查点降级：首次带原因原位改写为状态行；提示出过后静默移除。
  Future<void> _degradeCheckpoint(
    String taskId,
    CheckpointEvent event,
    String? hint,
    int generation,
  ) async {
    if (generation != _generationOf(taskId)) return;
    try {
      if (hint != null) {
        await _store().replaceCheckpointWithStatus(taskId, event, hint);
      } else {
        await _store().removeEvent(taskId, event);
      }
    } catch (_) {}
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
  /// 若工作区还原阶段部分失败，仍将已拍好的安全快照落库，确保用户可一键恢复。
  Future<AgentRollbackResult?> rollbackToCheckpoint(
    AgentTask task,
    CheckpointEvent checkpoint, {
    AgentRollbackMode mode = AgentRollbackMode.filesAndMessages,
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
      final latestCommits =
          eventsBefore
              .whereType<CheckpointEvent>()
              .where((e) => e.commits.isNotEmpty)
              .lastOrNull
              ?.commits ??
          const <String, String>{};

      AgentRollbackResult? result;
      if (mode != AgentRollbackMode.messagesOnly) {
        try {
          result = await _backend.rollback(
            taskId: task.id,
            workspaceId: workspaceId,
            commits: checkpoint.commits,
            latestCommits: latestCommits,
            cancelSignal: cancelSignal,
          );
        } on CheckpointRollbackPartialFailure catch (e) {
          // 部分仓库已还原而其余失败：把第 1 阶段落好的安全快照落为事件，
          // 用户可在 UI 直接一键回滚回中断前的原始状态。
          if (e.safetyCommits.isNotEmpty) {
            try {
              await _store().appendCheckpoint(
                task.id,
                commits: e.safetyCommits,
                label: '回滚中断前安全快照',
              );
              await _store().appendStatusChange(
                task.id,
                '${e.message}（已保存「回滚中断前安全快照」，可点击回滚恢复工作区）',
              );
            } catch (_) {}
          }
          throw StateError('${e.message}（已保存中断前安全快照，可在时间线点击回滚恢复）');
        }
      }

      // 文件回滚成功后再截断对话（失败时对话保持原样）；保留检查点
      // 事件本身作为锚点，之后追加的快照/状态事件从这里续增。
      if (mode != AgentRollbackMode.filesOnly) {
        final removed = [
          for (final e in eventsBefore)
            if (e.seq > checkpoint.seq) e,
        ];
        final survivors = [
          for (final e in eventsBefore)
            if (e.seq <= checkpoint.seq) e,
        ];
        await _store().truncateEventsAfter(task.id, checkpoint.seq);
        await _cleanupTruncatedEvents(removed);
        await _pruneTruncatedRefs(
          taskId: task.id,
          workspaceId: workspaceId,
          survivors: survivors,
          removed: removed,
          safetyCommits: result?.safetyCommits ?? const {},
        );
      }

      if (result != null) {
        await _store().appendCheckpoint(
          task.id,
          commits: result.safetyCommits,
          label: '回滚前自动快照',
        );
      }

      final ckpt = _checkpointSummary(checkpoint.commits);
      final fileNames = result == null
          ? ''
          : result.files.take(8).map((f) => f.path).join('、');
      await _store().appendStatusChange(task.id, switch (mode) {
        AgentRollbackMode.messagesOnly =>
          '已回滚对话到检查点 $ckpt（工作区文件未变）\n'
              '${modelNoteMarker('用户把对话回滚到了更早的检查点，之后的对话已删除，但工作区文件保持回滚前的样子，可能包含那段被删对话里做过的修改。继续之前先重新读取相关文件确认当前内容，不要凭记忆假设文件状态。')}',
        AgentRollbackMode.filesOnly =>
          '已回滚工作区到检查点 $ckpt'
              '${_fileSummary(result!.files)}'
              '（回滚前状态已保存为新检查点，可再回滚回来）\n'
              '${modelNoteMarker('用户把工作区文件还原到了检查点 $ckpt（对话保留）。上面对话里你做过的文件修改${result.files.isEmpty ? '' : '（涉及：$fileNames${result.files.length > 8 ? ' 等' : ''}）'}已经不在了，继续之前先重新读取相关文件，不要假设之前的修改还在。')}',
        AgentRollbackMode.filesAndMessages =>
          '已回滚对话与工作区到检查点 $ckpt'
              '${_fileSummary(result!.files)}'
              '（回滚前状态已保存为新检查点，可再回滚回来）',
      });
      return result;
    });
  }

  /// 对话截断后按存活白名单清理僵尸 ref：保留所有存活检查点与刚落盘的
  /// `safetyCommits` 引用的 commit，清理仅被已删除事件引用的 ref。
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

  /// 回滚截断后的级联清理：删除被截断工具事件的大输出落盘文件，
  /// 以及由被截断 spawn_subagent 派生的隐藏子任务（含其事件流）。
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

  /// 回滚预览：该检查点 vs 当前工作区会触达的文件清单（不改状态）。
  Future<List<RollbackFileChange>> previewRollback(
    AgentTask task,
    CheckpointEvent checkpoint, {
    Future<void>? cancelSignal,
  }) => _serialized(task.id, () async {
    final res = await _backend.previewRollback(
      workspaceId: task.workspaceId.isEmpty ? null : task.workspaceId,
      commits: checkpoint.commits,
      cancelSignal: cancelSignal,
    );
    return res.files;
  });

  /// 预览面板里单文件的文本 diff（检查点 vs 当前工作区）。
  Future<String> rollbackFileDiff(
    AgentTask task,
    CheckpointEvent checkpoint,
    RollbackFileChange file, {
    Future<void>? cancelSignal,
  }) => _backend.loadFileDiff(
    workspaceId: task.workspaceId.isEmpty ? null : task.workspaceId,
    commits: checkpoint.commits,
    file: file,
    cancelSignal: cancelSignal,
  );

  static String _fileSummary(List<RollbackFileChange> files) {
    if (files.isEmpty) return '';
    final names = files.take(5).map((f) => f.path.split('/').last).join('、');
    final more = files.length > 5 ? ' 等' : '';
    return '，还原 ${files.length} 个文件：$names$more';
  }

  /// 检查点的短摘要：首个 commit 短哈希，多仓库时附仓库数。
  static String _checkpointSummary(Map<String, String> commits) {
    final first = commits.values.firstOrNull ?? '';
    final short = first.length > 8 ? first.substring(0, 8) : first;
    return commits.length > 1 ? '$short 等 ${commits.length} 个仓库' : short;
  }
}
