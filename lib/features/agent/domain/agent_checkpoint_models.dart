/// 智能体检查点与回滚领域模型（零框架依赖）。
library;

/// 每个任务每个仓库保留的检查点 ref 上限；新快照落地后把更早的修剪掉。
const int kMaxCheckpointRefsPerTask = 50;

/// 未跟踪单文件超过此字节数时不打入 git 检查点对象库，避免大二进制拖慢快照。
const int kMaxCheckpointFileBytes = 10 * 1024 * 1024;

/// 预览时单仓库最多回传的差异条目数，防止海量变更撑爆内存。
const int kMaxPreviewFilesPerRepo = 2000;

/// 非 Git / SAF 写前账本检查点在 `CheckpointEvent.commits` 中的专用键。
const String kFileLedgerRepoKey = '__file_ledger__';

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

/// 工具调用对本地工作区文件的检查点触发范围（与 `isConcurrencySafe` 解耦）：
/// 浏览器 / 记忆 / 知识库 / 设置 / 生图 / 远端 MCP 等非工作区副作用工具返回 [none]。
enum ToolCheckpointScopeKind {
  /// 不修改本地工作区文件，跳过检查点快照。
  none,

  /// 仅修改明确的目标路径列表，按路径最长前缀匹配到对应 1~2 个仓库按需拍快照。
  paths,

  /// 无法静态定界（终端命令、非只读子代理、本地 stdio MCP 等），对全部缺失仓库拍快照。
  allRepos,
}

class ToolCheckpointScope {
  const ToolCheckpointScope.none()
    : kind = ToolCheckpointScopeKind.none,
      targetPaths = const [];

  const ToolCheckpointScope.paths(this.targetPaths)
    : kind = ToolCheckpointScopeKind.paths;

  const ToolCheckpointScope.allRepos()
    : kind = ToolCheckpointScopeKind.allRepos,
      targetPaths = const [];

  final ToolCheckpointScopeKind kind;
  final List<String> targetPaths;
}

/// UI 消费的回滚预览聚合结果（含 HEAD 偏移、截断与大文件跳过提示）。
class AgentRollbackPreview {
  const AgentRollbackPreview({
    required this.files,
    this.driftedRepos = const [],
    this.truncatedRepos = const {},
    this.skippedFiles = const {},
    this.conversationOnly = false,
  });

  final List<RollbackFileChange> files;

  /// 检查点之后 HEAD 发生过变化（commit / checkout / rebase）的仓库显示名列表。
  final List<String> driftedRepos;

  /// 超出单仓预览上限被截断的仓库（repoRoot → 总文件数）。
  final Map<String, int> truncatedRepos;

  /// 检查点跳过的大文件（repoRoot → 相对路径列表）。
  final Map<String, List<String>> skippedFiles;

  /// true 表示该检查点及其之后未触达任何 git 仓库，仅支持回滚对话。
  final bool conversationOnly;
}

/// 单个检查点的事件流派生统计（单次倒序 O(E) 扫描产生）。
class CheckpointStats {
  const CheckpointStats({
    required this.number,
    required this.fileCount,
    required this.messageCount,
    required this.isExpired,
    required this.hasEffectiveFileSnapshot,
  });

  /// 本任务里第几个检查点（从 1 开始）。
  final int number;

  /// 检查点之后被智能体改动的文件数（去重）。
  final int fileCount;

  /// 检查点之后的用户 + 助手消息条数。
  final int messageCount;

  /// 是否存在任一仓库后续不同快照数达到 [kMaxCheckpointRefsPerTask]。
  final bool isExpired;

  /// 区间 `[checkpoint.seq, 最新]` 内是否存在至少一个有效 git 快照。
  final bool hasEffectiveFileSnapshot;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CheckpointStats &&
          number == other.number &&
          fileCount == other.fileCount &&
          messageCount == other.messageCount &&
          isExpired == other.isExpired &&
          hasEffectiveFileSnapshot == other.hasEffectiveFileSnapshot;

  @override
  int get hashCode => Object.hash(
    number,
    fileCount,
    messageCount,
    isExpired,
    hasEffectiveFileSnapshot,
  );
}

/// 单个工作区的检查点存储占用统计（Git ref / 影子索引 + 本地写前账本对象库）。
class CheckpointStorageSummary {
  const CheckpointStorageSummary({
    required this.workspaceId,
    required this.workspaceName,
    required this.canExec,
    this.gitRepoCount = 0,
    this.gitRefCount = 0,
    this.gitIndexBytes = 0,
    this.ledgerCount = 0,
    this.ledgerObjectCount = 0,
    this.ledgerBytes = 0,
    this.error,
  });

  final String workspaceId;
  final String workspaceName;
  final bool canExec;
  final int gitRepoCount;
  final int gitRefCount;
  final int gitIndexBytes;
  final int ledgerCount;
  final int ledgerObjectCount;
  final int ledgerBytes;
  final String? error;

  int get totalBytes => gitIndexBytes + ledgerBytes;
  bool get hasAnyData =>
      gitRefCount > 0 ||
      gitIndexBytes > 0 ||
      ledgerCount > 0 ||
      ledgerBytes > 0;

  /// 空统计（尚未测量时的占位）。
  static CheckpointStorageSummary empty(CheckpointStorageWorkspace ws) =>
      CheckpointStorageSummary(
        workspaceId: ws.id,
        workspaceName: ws.name,
        canExec: ws.canExec,
      );

  /// 用最新的工作区配置（名称 / 能力）覆盖，保留已有统计值。
  CheckpointStorageSummary withWorkspace(CheckpointStorageWorkspace ws) =>
      _copy(name: ws.name, canExec: ws.canExec);

  CheckpointStorageSummary withGit(CheckpointGitUsage git) => _copy(
    gitRepoCount: git.repoCount,
    gitRefCount: git.refCount,
    gitIndexBytes: git.indexBytes,
    error: git.error,
    replaceError: true,
  );

  CheckpointStorageSummary withLedger(CheckpointLedgerUsage ledger) => _copy(
    ledgerCount: ledger.ledgerCount,
    ledgerObjectCount: ledger.objectCount,
    ledgerBytes: ledger.bytes,
  );

  CheckpointStorageSummary _copy({
    String? name,
    bool? canExec,
    int? gitRepoCount,
    int? gitRefCount,
    int? gitIndexBytes,
    int? ledgerCount,
    int? ledgerObjectCount,
    int? ledgerBytes,
    String? error,
    bool replaceError = false,
  }) => CheckpointStorageSummary(
    workspaceId: workspaceId,
    workspaceName: name ?? workspaceName,
    canExec: canExec ?? this.canExec,
    gitRepoCount: gitRepoCount ?? this.gitRepoCount,
    gitRefCount: gitRefCount ?? this.gitRefCount,
    gitIndexBytes: gitIndexBytes ?? this.gitIndexBytes,
    ledgerCount: ledgerCount ?? this.ledgerCount,
    ledgerObjectCount: ledgerObjectCount ?? this.ledgerObjectCount,
    ledgerBytes: ledgerBytes ?? this.ledgerBytes,
    error: replaceError ? error : this.error,
  );
}

/// 设置页可统计的工作区（列出时不执行命令、不建立连接）。
class CheckpointStorageWorkspace {
  const CheckpointStorageWorkspace({
    required this.id,
    required this.name,
    required this.canExec,
    this.isRemote = false,
    this.connected = true,
  });

  final String id;
  final String name;
  final bool canExec;
  final bool isRemote;
  final bool connected;

  /// 远程且当前未连接：自动统计时跳过 Git 部分，避免白等连接超时。
  bool get offline => isRemote && !connected;
}

/// 单个工作区 Git 检查点 ref 与影子索引占用。
class CheckpointGitUsage {
  const CheckpointGitUsage({
    this.repoCount = 0,
    this.refCount = 0,
    this.indexBytes = 0,
    this.error,
  });

  final int repoCount;
  final int refCount;
  final int indexBytes;
  final String? error;
}

/// 单个工作区本地写前账本占用。
class CheckpointLedgerUsage {
  const CheckpointLedgerUsage({
    this.ledgerCount = 0,
    this.objectCount = 0,
    this.bytes = 0,
  });

  final int ledgerCount;
  final int objectCount;
  final int bytes;
}

/// 上一次统计结果的快照（持久化，用于设置页秒开）。
class CheckpointStorageSnapshot {
  const CheckpointStorageSnapshot({
    required this.measuredAt,
    required this.summaries,
  });

  final DateTime measuredAt;
  final List<CheckpointStorageSummary> summaries;
}
