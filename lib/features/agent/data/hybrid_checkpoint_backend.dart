import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_backend.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_models.dart';

/// 混合检查点路由后端：
/// - 工作区可执行且包含 Git 仓库 → 优先走 [gitBackend]（批量 POSIX 脚本，覆盖终端命令与全仓库状态）；
/// - 纯 SAF 后端或无 `.git` 目录 → 自动无缝回退至 [ledgerBackend]（工具级写前账本，支持二进制与四态回滚）；
/// - 预览 / Diff / 回滚 / 截断清理按 `commits` 键自动路由（`kFileLedgerRepoKey` → 账本，其余 → Git）。
class HybridCheckpointBackend implements AgentCheckpointBackend {
  HybridCheckpointBackend({
    required AgentCheckpointBackend gitBackend,
    required AgentCheckpointBackend ledgerBackend,
  }) : _git = gitBackend,
       _ledger = ledgerBackend;

  final AgentCheckpointBackend _git;
  final AgentCheckpointBackend _ledger;

  static bool _shouldFallbackToLedger(String? unavailableReason) {
    if (unavailableReason == null || unavailableReason.isEmpty) return false;
    return unavailableReason.contains('SAF') ||
        unavailableReason.contains('没有发现 git 仓库');
  }

  static ({Map<String, String> git, Map<String, String> ledger}) _splitCommits(
    Map<String, String> commits,
  ) {
    final git = <String, String>{};
    final ledger = <String, String>{};
    for (final MapEntry(:key, :value) in commits.entries) {
      if (key == kFileLedgerRepoKey) {
        ledger[key] = value;
      } else {
        git[key] = value;
      }
    }
    return (git: git, ledger: ledger);
  }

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
    // 若本轮锚点已经在使用账本模式，直接沿用账本增量追加，避免每次再试探 git。
    if (existingLedgerId != null && existingLedgerId.isNotEmpty) {
      return _ledger.createCheckpoint(
        taskId: taskId,
        workspaceId: workspaceId,
        previous: previous,
        targetPaths: targetPaths,
        alreadySnapshottedRepos: alreadySnapshottedRepos,
        existingLedgerId: existingLedgerId,
        toolName: toolName,
        toolArgsJson: toolArgsJson,
        cancelSignal: cancelSignal,
      );
    }

    final gitRes = await _git.createCheckpoint(
      taskId: taskId,
      workspaceId: workspaceId,
      previous: previous,
      targetPaths: targetPaths,
      alreadySnapshottedRepos: alreadySnapshottedRepos,
      existingLedgerId: existingLedgerId,
      toolName: toolName,
      toolArgsJson: toolArgsJson,
      cancelSignal: cancelSignal,
    );
    if (gitRes.commits != null ||
        !_shouldFallbackToLedger(gitRes.unavailableReason)) {
      return gitRes;
    }

    return _ledger.createCheckpoint(
      taskId: taskId,
      workspaceId: workspaceId,
      previous: previous,
      targetPaths: targetPaths,
      alreadySnapshottedRepos: alreadySnapshottedRepos,
      existingLedgerId: existingLedgerId,
      toolName: toolName,
      toolArgsJson: toolArgsJson,
      cancelSignal: cancelSignal,
    );
  }

  @override
  Future<CheckpointPreviewResult> previewRollback({
    required String? workspaceId,
    required Map<String, String> commits,
    Map<String, List<String>> skippedFiles = const {},
    Future<void>? cancelSignal,
  }) async {
    final split = _splitCommits(commits);
    if (split.ledger.isEmpty) {
      return _git.previewRollback(
        workspaceId: workspaceId,
        commits: split.git,
        skippedFiles: skippedFiles,
        cancelSignal: cancelSignal,
      );
    }
    if (split.git.isEmpty) {
      return _ledger.previewRollback(
        workspaceId: workspaceId,
        commits: split.ledger,
        skippedFiles: skippedFiles,
        cancelSignal: cancelSignal,
      );
    }

    final gitPrev = await _git.previewRollback(
      workspaceId: workspaceId,
      commits: split.git,
      skippedFiles: skippedFiles,
      cancelSignal: cancelSignal,
    );
    final ledgerPrev = await _ledger.previewRollback(
      workspaceId: workspaceId,
      commits: split.ledger,
      skippedFiles: skippedFiles,
      cancelSignal: cancelSignal,
    );
    return CheckpointPreviewResult(
      files: [...gitPrev.files, ...ledgerPrev.files],
      headCommits: {...gitPrev.headCommits, ...ledgerPrev.headCommits},
      truncatedRepos: {...gitPrev.truncatedRepos, ...ledgerPrev.truncatedRepos},
    );
  }

  @override
  Future<String> loadFileDiff({
    required String? workspaceId,
    required Map<String, String> commits,
    required RollbackFileChange file,
    Future<void>? cancelSignal,
  }) {
    if (file.repoRoot == kFileLedgerRepoKey ||
        (commits.containsKey(kFileLedgerRepoKey) && commits.length == 1)) {
      return _ledger.loadFileDiff(
        workspaceId: workspaceId,
        commits: commits,
        file: file,
        cancelSignal: cancelSignal,
      );
    }
    return _git.loadFileDiff(
      workspaceId: workspaceId,
      commits: commits,
      file: file,
      cancelSignal: cancelSignal,
    );
  }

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
    final split = _splitCommits(commits);
    if (split.ledger.isEmpty) {
      return _git.rollback(
        taskId: taskId,
        workspaceId: workspaceId,
        commits: split.git,
        latestCommits: latestCommits,
        skippedFiles: skippedFiles,
        selectedFilesByRepo: selectedFilesByRepo,
        cancelSignal: cancelSignal,
      );
    }
    if (split.git.isEmpty) {
      return _ledger.rollback(
        taskId: taskId,
        workspaceId: workspaceId,
        commits: split.ledger,
        latestCommits: latestCommits,
        skippedFiles: skippedFiles,
        selectedFilesByRepo: selectedFilesByRepo,
        cancelSignal: cancelSignal,
      );
    }

    final gitRes = await _git.rollback(
      taskId: taskId,
      workspaceId: workspaceId,
      commits: split.git,
      latestCommits: latestCommits,
      skippedFiles: skippedFiles,
      selectedFilesByRepo: selectedFilesByRepo,
      cancelSignal: cancelSignal,
    );
    try {
      final ledgerRes = await _ledger.rollback(
        taskId: taskId,
        workspaceId: workspaceId,
        commits: split.ledger,
        latestCommits: latestCommits,
        skippedFiles: skippedFiles,
        selectedFilesByRepo: selectedFilesByRepo,
        cancelSignal: cancelSignal,
      );
      return AgentRollbackResult(
        safetyCommits: {...gitRes.safetyCommits, ...ledgerRes.safetyCommits},
        files: [...gitRes.files, ...ledgerRes.files],
        headCommits: {...gitRes.headCommits, ...ledgerRes.headCommits},
      );
    } on CheckpointRollbackPartialFailure catch (e) {
      throw CheckpointRollbackPartialFailure(
        message: e.message,
        safetyCommits: {...gitRes.safetyCommits, ...e.safetyCommits},
      );
    }
  }

  @override
  Future<void> pruneUnreferencedRefs({
    required String taskId,
    required String? workspaceId,
    required Map<String, Set<String>> keepCommitsByRepo,
    Future<void>? cancelSignal,
  }) async {
    final gitKeep = <String, Set<String>>{};
    final ledgerKeep = <String, Set<String>>{};
    for (final MapEntry(:key, :value) in keepCommitsByRepo.entries) {
      if (key == kFileLedgerRepoKey) {
        ledgerKeep[key] = value;
      } else {
        gitKeep[key] = value;
      }
    }
    if (gitKeep.isNotEmpty) {
      await _git.pruneUnreferencedRefs(
        taskId: taskId,
        workspaceId: workspaceId,
        keepCommitsByRepo: gitKeep,
        cancelSignal: cancelSignal,
      );
    }
    if (ledgerKeep.isNotEmpty) {
      await _ledger.pruneUnreferencedRefs(
        taskId: taskId,
        workspaceId: workspaceId,
        keepCommitsByRepo: ledgerKeep,
        cancelSignal: cancelSignal,
      );
    }
  }

  @override
  Future<void> cleanupTasks({
    required String? workspaceId,
    required List<String> taskIds,
    Iterable<String> knownRepoRoots = const [],
    Future<void>? cancelSignal,
  }) async {
    final gitRoots = [
      for (final r in knownRepoRoots)
        if (r.isNotEmpty && r != kFileLedgerRepoKey) r,
    ];
    await _git.cleanupTasks(
      workspaceId: workspaceId,
      taskIds: taskIds,
      knownRepoRoots: gitRoots,
      cancelSignal: cancelSignal,
    );
    await _ledger.cleanupTasks(
      workspaceId: workspaceId,
      taskIds: taskIds,
      cancelSignal: cancelSignal,
    );
  }

  @override
  void invalidateCache([String? workspaceId]) {
    _git.invalidateCache(workspaceId);
    _ledger.invalidateCache(workspaceId);
  }
}
