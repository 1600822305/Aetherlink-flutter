/// 智能体检查点与回滚领域模型（零框架依赖）。
library;

/// 每个任务每个仓库保留的检查点 ref 上限；新快照落地后把更早的修剪掉。
const int kMaxCheckpointRefsPerTask = 50;

/// 未跟踪单文件超过此字节数时不打入 git 检查点对象库，避免大二进制拖慢快照。
const int kMaxCheckpointFileBytes = 10 * 1024 * 1024;

/// 预览时单仓库最多回传的差异条目数，防止海量变更撑爆内存。
const int kMaxPreviewFilesPerRepo = 2000;

/// 回滚对文件的动作：检查点之后新增的会被删除，被改的会还原，被删的会恢复。
enum RollbackFileKind {
  /// 检查点之后新增 → 回滚将删除。
  added,

  /// 检查点之后被修改 → 回滚将还原。
  modified,

  /// 检查点之后被删除 → 回滚将恢复。
  deleted,
}

/// 回滚会触达的一个文件（检查点与当前状态的差异条目）。
class RollbackFileChange {
  const RollbackFileChange({
    required this.path,
    required this.kind,
    this.repoRoot = '',
    this.repoName = '',
    this.insertions,
    this.deletions,
  });

  /// 仓库根相对路径。
  final String path;

  final RollbackFileKind kind;

  /// 所属仓库根（检查点 commits 的键；旧单仓库数据为空串）。
  final String repoRoot;

  /// 仓库根尾段，多仓库预览面板展示归属用。
  final String repoName;

  /// 检查点之后新增/删除的行数（numstat）；二进制或取不到时 null。
  final int? insertions;
  final int? deletions;

  RollbackFileChange withStats({int? insertions, int? deletions}) =>
      RollbackFileChange(
        path: path,
        kind: kind,
        repoRoot: repoRoot,
        repoName: repoName,
        insertions: insertions ?? this.insertions,
        deletions: deletions ?? this.deletions,
      );

  RollbackFileChange withRepo(String root, String name) => RollbackFileChange(
    path: path,
    kind: kind,
    repoRoot: root,
    repoName: name,
    insertions: insertions,
    deletions: deletions,
  );
}

/// 检查点创建结果：成功给 [commits]（仓库根 → commit），不可用给 [unavailableReason]。
class AgentCheckpointResult {
  const AgentCheckpointResult.ok(
    Map<String, String> this.commits, {
    this.headCommits = const {},
    this.skippedFiles = const {},
    this.reposTruncated = false,
  }) : unavailableReason = null;

  const AgentCheckpointResult.unavailable(String this.unavailableReason)
    : commits = null,
      headCommits = const {},
      skippedFiles = const {},
      reposTruncated = false;

  final Map<String, String>? commits;
  final Map<String, String> headCommits;
  final Map<String, List<String>> skippedFiles;
  final bool reposTruncated;
  final String? unavailableReason;
}

/// 回滚预览结果：包含聚合的文件差异清单、各仓当前 HEAD 以及截断/缺失信息。
class CheckpointPreviewResult {
  const CheckpointPreviewResult({
    required this.files,
    this.headCommits = const {},
    this.truncatedRepos = const {},
  });

  final List<RollbackFileChange> files;
  final Map<String, String> headCommits;

  /// 超出 [kMaxPreviewFilesPerRepo] 截断的仓库（repoRoot → 总文件数）。
  final Map<String, int> truncatedRepos;
}

/// 回滚结果：[safetyCommits] 是回滚前自动落的安全快照（可再回滚回来），
/// [files] 是本次回滚实际触达的文件清单（检查点 vs 回滚前状态）。
class AgentRollbackResult {
  const AgentRollbackResult({
    required this.safetyCommits,
    required this.files,
    this.headCommits = const {},
  });

  final Map<String, String> safetyCommits;
  final List<RollbackFileChange> files;
  final Map<String, String> headCommits;
}

/// 多仓库回滚在第 2 阶段（工作区还原）部分失败时抛出：
/// 已在第 1 阶段落好的 [safetyCommits] 随异常传回，供服务层落为恢复锚点。
class CheckpointRollbackPartialFailure implements Exception {
  const CheckpointRollbackPartialFailure({
    required this.message,
    required this.safetyCommits,
  });

  final String message;
  final Map<String, String> safetyCommits;

  @override
  String toString() => message;
}

/// 仓库发现结果（domain 视角）。
class CheckpointRepoDiscovery {
  const CheckpointRepoDiscovery({
    required this.roots,
    this.truncated = false,
    this.physicalRoot,
  });

  final List<String> roots;
  final bool truncated;
  final String? physicalRoot;
}

/// 单仓库批量快照协议解析结果。
class CheckpointSnapshotRepoOutcome {
  const CheckpointSnapshotRepoOutcome({
    required this.repoRoot,
    this.commit,
    this.reused = false,
    this.headCommit,
    this.skippedFiles = const [],
    this.error,
  });

  final String repoRoot;
  final String? commit;
  final bool reused;
  final String? headCommit;
  final List<String> skippedFiles;
  final String? error;
}

/// 单仓库批量预览协议解析结果。
class CheckpointPreviewRepoOutcome {
  const CheckpointPreviewRepoOutcome({
    required this.repoRoot,
    this.missing = false,
    this.headCommit,
    this.files = const [],
    this.truncatedTotal,
    this.error,
  });

  final String repoRoot;
  final bool missing;
  final String? headCommit;
  final List<RollbackFileChange> files;
  final int? truncatedTotal;
  final String? error;
}

/// 单仓库批量还原协议解析结果。
class CheckpointRestoreRepoOutcome {
  const CheckpointRestoreRepoOutcome({
    required this.repoRoot,
    this.skipped = false,
    this.files = const [],
    this.error,
  });

  final String repoRoot;
  final bool skipped;
  final List<RollbackFileChange> files;
  final String? error;
}
