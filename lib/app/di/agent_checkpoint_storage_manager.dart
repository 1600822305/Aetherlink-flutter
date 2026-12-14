import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/features/agent/data/checkpoint_storage_commands.dart';
import 'package:aetherlink_flutter/features/agent/data/checkpoint_storage_store.dart';
import 'package:aetherlink_flutter/features/agent/data/file_ledger_checkpoint_backend.dart';
import 'package:aetherlink_flutter/features/agent/data/git_batch_checkpoint_backend.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_backend.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_models.dart';
import 'package:aetherlink_flutter/features/workspace/application/workspace_backend_provider.dart';
import 'package:aetherlink_flutter/features/workspace/application/workspace_git_status.dart';
import 'package:aetherlink_flutter/features/workspace/domain/workspace.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/file_editor_support.dart';

/// 设置页检查点占用统计与清理（组合根实现）。
///
/// 统计拆成「列工作区 / 本地账本 / Git」三步，由 application 层并行调度、
/// 逐个回填；Git 部分每个工作区只跑一次命令，并优先只查登记过的检查点仓库。
class AppAgentCheckpointStorageManager
    implements AgentCheckpointStorageManager {
  const AppAgentCheckpointStorageManager(
    this._ref, {
    required FileLedgerCheckpointBackend ledgerBackend,
    required CheckpointRepoRegistry registry,
    required CheckpointStorageCacheStore cache,
  }) : _ledgerBackend = ledgerBackend,
       _registry = registry,
       _cache = cache;

  final Ref _ref;
  final FileLedgerCheckpointBackend _ledgerBackend;
  final CheckpointRepoRegistry _registry;
  final CheckpointStorageCacheStore _cache;

  Future<List<Workspace>> _workspaces() async {
    try {
      return await loadWorkspaces(_ref);
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<List<CheckpointStorageWorkspace>> listWorkspaces() async {
    return [
      for (final ws in await _workspaces())
        () {
          final backend = _ref.read(workspaceBackendProvider(ws));
          return CheckpointStorageWorkspace(
            id: ws.id,
            name: ws.name,
            canExec: backend.capabilities.canExec,
            isRemote: backend.capabilities.isRemote,
            connected: backend.isConnected,
          );
        }(),
    ];
  }

  @override
  Future<CheckpointLedgerUsage> measureLedger(String workspaceId) async {
    final r = await _ledgerBackend.measureStorage(workspaceId);
    return CheckpointLedgerUsage(
      ledgerCount: r.ledgerCount,
      objectCount: r.objectCount,
      bytes: r.totalBytes,
    );
  }

  @override
  Future<CheckpointGitUsage> measureGit(
    String workspaceId, {
    bool deep = false,
  }) async {
    final ws = (await _workspaces())
        .where((w) => w.id == workspaceId)
        .firstOrNull;
    if (ws == null) return const CheckpointGitUsage();
    final backend = _ref.read(workspaceBackendProvider(ws));
    if (!backend.capabilities.canExec) return const CheckpointGitUsage();

    final known = deep ? null : await _registry.rootsFor(workspaceId);
    // 已完整发现过且从未建过检查点：不需要跑任何命令。
    if (known != null && known.isEmpty) return const CheckpointGitUsage();
    final command = known != null
        ? buildMeasureKnownCheckpointReposCommand(known)
        : buildDiscoverAndMeasureCheckpointsCommand(
            ws.root,
            maxDepth: kGitDiscoverMaxDepth,
            maxRepos: kGitDiscoverMaxRepos,
          );
    try {
      final res = await backend.exec(
        command,
        workingDirectory: ws.root,
        timeout: Duration(seconds: known != null ? 20 : 40),
      );
      if (res.timedOut) {
        return const CheckpointGitUsage(error: '统计超时（仓库过大或存储过慢）');
      }
      final repos = parseCheckpointMeasureRecords(res.stdout);
      if (known == null) {
        await _registry.recordDiscovered(workspaceId, [
          for (final r in repos)
            if (r.hasData) r.repoRoot,
        ]);
      }
      return summarizeCheckpointMeasures(repos);
    } catch (e) {
      return CheckpointGitUsage(error: '$e');
    }
  }

  @override
  Future<CheckpointStorageSnapshot?> readCache() => _cache.read();

  @override
  Future<void> writeCache(CheckpointStorageSnapshot snapshot) =>
      _cache.write(snapshot);

  @override
  Future<void> clearWorkspace(String workspaceId) async {
    await _ledgerBackend.clearAllLedgers(workspaceId);
    final ws = (await _workspaces())
        .where((w) => w.id == workspaceId)
        .firstOrNull;
    if (ws == null) return;
    final backend = _ref.read(workspaceBackendProvider(ws));
    if (!backend.capabilities.canExec) return;
    try {
      final discovery = await discoverGitReposDetailed(backend, ws.root);
      final roots = {
        ...discovery.roots,
        ...?await _registry.rootsFor(workspaceId),
      };
      final cmd = GitBatchCheckpointBackend.buildClearAllCheckpointsCommand(
        roots.toList(),
      );
      if (cmd.isEmpty) return;
      await backend.exec(
        cmd,
        workingDirectory: ws.root,
        timeout: const Duration(minutes: 1),
      );
    } catch (_) {}
  }

  @override
  Future<void> clearAll() async {
    for (final ws in await _workspaces()) {
      await clearWorkspace(ws.id);
    }
  }
}
