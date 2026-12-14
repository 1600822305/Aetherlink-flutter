import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_models.dart';

/// 智能体检查点后端抽象（domain 层，零框架依赖）。
abstract class AgentCheckpointBackend {
  /// 为指定任务的工作区拍一次批量快照（返回各仓库 root → commit，或账本键 → ledgerId）。
  ///
  /// - [targetPaths] 非空时仅按路径最长前缀匹配目标仓库按需拍快照；若存在路径
  ///   无法匹配任何已知仓库则保守回退全量仓库。
  /// - [alreadySnapshottedRepos] 为本轮检查点已拍过的仓库集合；目标仓库全部命中
  ///   时直接返回空 commits（0 次 exec）。
  /// - [existingLedgerId]、[toolName]、[toolArgsJson] 供非 Git / SAF 写前账本
  ///   在同轮内增量追加新触达文件的写前快照（Git 后端忽略）。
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
  });

  /// 回滚预览：不修改工作区与 `.git/objects/`，返回检查点 vs 当前状态的差异清单。
  Future<CheckpointPreviewResult> previewRollback({
    required String? workspaceId,
    required Map<String, String> commits,
    Map<String, List<String>> skippedFiles = const {},
    Future<void>? cancelSignal,
  });

  /// 加载单个文件「检查点 vs 当前工作区」的文本 diff。
  Future<String> loadFileDiff({
    required String? workspaceId,
    required Map<String, String> commits,
    required RollbackFileChange file,
    Future<void>? cancelSignal,
  });

  /// 执行回滚：第 1 步校验全部目标提交并拍安全快照；第 2 步仅还原有差异仓库。
  /// [selectedFilesByRepo] 非空时仅还原选中的仓库与相对路径（选择性回滚）。
  /// 若第 2 步部分失败，抛出 [CheckpointRollbackPartialFailure] 并附带已落盘的
  /// `safetyCommits`，供服务层落为恢复锚点。
  Future<AgentRollbackResult> rollback({
    required String taskId,
    required String? workspaceId,
    required Map<String, String> commits,
    Map<String, String> latestCommits = const {},
    Map<String, List<String>> skippedFiles = const {},
    Map<String, List<String>>? selectedFilesByRepo,
    Future<void>? cancelSignal,
  });

  /// 对话截断后清理僵尸 ref：保留 [keepCommitsByRepo] 中仍在存活检查点里引用的
  /// commit 对应的 ref，其余删除。
  Future<void> pruneUnreferencedRefs({
    required String taskId,
    required String? workspaceId,
    required Map<String, Set<String>> keepCommitsByRepo,
    Future<void>? cancelSignal,
  });

  /// 批量清理同工作区下多个任务的全部检查点 ref 与影子索引（删任务/删档案联动）。
  Future<void> cleanupTasks({
    required String? workspaceId,
    required List<String> taskIds,
    Iterable<String> knownRepoRoots = const [],
    Future<void>? cancelSignal,
  });

  /// 作废仓库发现缓存（[workspaceId] 为 null 时清空全部）。
  void invalidateCache([String? workspaceId]);
}

/// 设置页检查点存储统计与一键清理管理接口（domain 层，零框架依赖）。
abstract class AgentCheckpointStorageManager {
  /// 列出全部已配置工作区（只读配置，不执行命令、不建立连接）。
  Future<List<CheckpointStorageWorkspace>> listWorkspaces();

  /// 统计本地写前账本占用（纯本机文件，很快）。
  Future<CheckpointLedgerUsage> measureLedger(String workspaceId);

  /// 统计 Git 检查点 ref 与影子索引（每个工作区单次 exec）。
  ///
  /// 默认只查已记录的检查点仓库；[deep] 为 true 或尚无记录时在工作区内
  /// 重新发现仓库（发现与统计合并在同一条命令里）。
  Future<CheckpointGitUsage> measureGit(
    String workspaceId, {
    bool deep = false,
  });

  /// 读取上一次统计快照；没有或损坏时返回 null。
  Future<CheckpointStorageSnapshot?> readCache();

  /// 保存统计快照。
  Future<void> writeCache(CheckpointStorageSnapshot snapshot);

  /// 清理单个工作区的全部历史检查点 ref、影子索引与写前账本。
  Future<void> clearWorkspace(String workspaceId);

  /// 一键清理全部工作区的历史检查点缓存。
  Future<void> clearAll();
}
