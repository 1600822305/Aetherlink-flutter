import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:aetherlink_flutter/app/di/agent_workspace_access.dart';
import 'package:aetherlink_flutter/features/agent/data/file_ledger_checkpoint_backend.dart';
import 'package:aetherlink_flutter/features/agent/data/git_batch_checkpoint_backend.dart';
import 'package:aetherlink_flutter/features/agent/data/hybrid_checkpoint_backend.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_backend.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_models.dart';
import 'package:aetherlink_flutter/features/workspace/application/workspace_backend_provider.dart';
import 'package:aetherlink_flutter/features/workspace/application/workspace_git_status.dart';
import 'package:aetherlink_flutter/features/workspace/domain/workspace.dart';
import 'package:aetherlink_flutter/features/workspace/domain/workspace_backend.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/file_editor_support.dart';

export 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_backend.dart';
export 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_models.dart';

Future<Directory> _fileHistoryDirForWorkspace(String workspaceId) async {
  final support = await getApplicationSupportDirectory();
  return Directory(p.join(support.path, 'file_history', workspaceId));
}

final _gitCheckpointBackendProvider = Provider<GitBatchCheckpointBackend>((
  ref,
) {
  return GitBatchCheckpointBackend(
    resolveTarget: (workspaceId) async {
      // 检查点/回滚是破坏性操作，绑定解析失败不回退到其他工作区。
      final resolved = await resolveAgentWorkspace(
        ref,
        workspaceId,
        allowFallback: false,
      );
      if (resolved == null) {
        return (target: null, unavailableReason: '绑定的工作区不可用（未绑定或已被移除）');
      }
      final (workspace, backend) = resolved;
      return (
        target: _WorkspaceBackendCheckpointTarget(workspace, backend),
        unavailableReason: null,
      );
    },
  );
});

final _fileLedgerCheckpointBackendProvider =
    Provider<FileLedgerCheckpointBackend>((ref) {
      return FileLedgerCheckpointBackend(
        resolveTarget: (workspaceId) async {
          final resolved = await resolveAgentWorkspace(
            ref,
            workspaceId,
            allowFallback: false,
          );
          if (resolved == null) {
            return (target: null, unavailableReason: '绑定的工作区不可用（未绑定或已被移除）');
          }
          final (workspace, backend) = resolved;
          return (
            target: _WorkspaceBackendFileLedgerTarget(workspace, backend),
            unavailableReason: null,
          );
        },
        resolveStoreDir: _fileHistoryDirForWorkspace,
      );
    });

/// 检查点后端组合根：优先走 Git 批量协议，纯 SAF 或无 `.git` 工作区自动无缝路由至
/// 工具级写前账本（[FileLedgerCheckpointBackend]）。
final agentCheckpointBackendProvider = Provider<AgentCheckpointBackend>((ref) {
  return HybridCheckpointBackend(
    gitBackend: ref.watch(_gitCheckpointBackendProvider),
    ledgerBackend: ref.watch(_fileLedgerCheckpointBackendProvider),
  );
});

/// 设置页检查点存储统计与一键清理管理器组合根。
final agentCheckpointStorageManagerProvider =
    Provider<AgentCheckpointStorageManager>((ref) {
      return _AppAgentCheckpointStorageManager(
        ref,
        ref.watch(_fileLedgerCheckpointBackendProvider),
      );
    });

/// 批量清理多个任务的检查点 ref、影子索引与写前账本（删任务 / 删档案联动）：
/// 按 workspaceId 分组，每个工作区仅触发 1 次批量 `exec`。
Future<void> cleanupAgentCheckpointTasks(
  Ref ref,
  List<({String taskId, String? workspaceId, Iterable<String> knownRepoRoots})>
  tasks,
) async {
  if (tasks.isEmpty) return;
  final backend = ref.read(agentCheckpointBackendProvider);
  final groupedIds = <String?, List<String>>{};
  final groupedRoots = <String?, Set<String>>{};
  for (final item in tasks) {
    final wsId = item.workspaceId != null && item.workspaceId!.isNotEmpty
        ? item.workspaceId
        : null;
    if (wsId == null) continue;
    (groupedIds[wsId] ??= []).add(item.taskId);
    (groupedRoots[wsId] ??= <String>{}).addAll(item.knownRepoRoots);
  }
  for (final entry in groupedIds.entries) {
    await backend.cleanupTasks(
      workspaceId: entry.key,
      taskIds: entry.value,
      knownRepoRoots: groupedRoots[entry.key] ?? const {},
    );
  }
}

class _AppAgentCheckpointStorageManager
    implements AgentCheckpointStorageManager {
  const _AppAgentCheckpointStorageManager(this._ref, this._ledgerBackend);

  final Ref _ref;
  final FileLedgerCheckpointBackend _ledgerBackend;

  @override
  Future<List<CheckpointStorageSummary>> inspectAll() async {
    List<Workspace> workspaces;
    try {
      workspaces = await loadWorkspaces(_ref);
    } catch (_) {
      workspaces = const [];
    }
    final summaries = <CheckpointStorageSummary>[];
    for (final ws in workspaces) {
      final ledger = await _ledgerBackend.measureStorage(ws.id);
      final backend = _ref.read(workspaceBackendProvider(ws));
      final canExec = backend.capabilities.canExec;
      var gitRepoCount = 0;
      var gitRefCount = 0;
      var gitIndexBytes = 0;
      String? error;

      if (canExec) {
        try {
          final discovery = await discoverGitReposDetailed(backend, ws.root);
          if (discovery.roots.isNotEmpty) {
            final cmd =
                GitBatchCheckpointBackend.buildMeasureAllCheckpointsCommand(
                  discovery.roots,
                );
            final res = await backend.exec(
              cmd,
              workingDirectory: ws.root,
              timeout: const Duration(seconds: 30),
            );
            final measured =
                GitBatchCheckpointBackend.parseMeasureAllCheckpointsOutput(
                  res.stdout,
                );
            gitRepoCount = measured.repoCount;
            gitRefCount = measured.refCount;
            gitIndexBytes = measured.indexBytes;
          }
        } catch (e) {
          error = '$e';
        }
      }

      summaries.add(
        CheckpointStorageSummary(
          workspaceId: ws.id,
          workspaceName: ws.name,
          canExec: canExec,
          gitRepoCount: gitRepoCount,
          gitRefCount: gitRefCount,
          gitIndexBytes: gitIndexBytes,
          ledgerCount: ledger.ledgerCount,
          ledgerObjectCount: ledger.objectCount,
          ledgerBytes: ledger.totalBytes,
          error: error,
        ),
      );
    }
    return summaries;
  }

  @override
  Future<void> clearWorkspace(String workspaceId) async {
    await _ledgerBackend.clearAllLedgers(workspaceId);
    final resolved = await resolveAgentWorkspace(
      _ref,
      workspaceId,
      allowFallback: false,
    );
    if (resolved == null) return;
    final (ws, backend) = resolved;
    if (!backend.capabilities.canExec) return;
    try {
      final discovery = await discoverGitReposDetailed(backend, ws.root);
      if (discovery.roots.isEmpty) return;
      final cmd = GitBatchCheckpointBackend.buildClearAllCheckpointsCommand(
        discovery.roots,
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
    List<Workspace> workspaces;
    try {
      workspaces = await loadWorkspaces(_ref);
    } catch (_) {
      workspaces = const [];
    }
    for (final ws in workspaces) {
      await clearWorkspace(ws.id);
    }
  }
}

class _WorkspaceBackendCheckpointTarget implements CheckpointWorkspaceTarget {
  const _WorkspaceBackendCheckpointTarget(this._workspace, this._backend);

  final Workspace _workspace;
  final WorkspaceBackend _backend;

  @override
  String get workspaceId => _workspace.id;

  @override
  String get workspaceRoot => _workspace.root;

  @override
  bool get canExec => _backend.capabilities.canExec;

  @override
  Future<CheckpointExecResult> exec(
    String command, {
    String? workingDirectory,
    Duration? timeout,
    Future<void>? cancelSignal,
  }) async {
    final res = await _backend.exec(
      command,
      workingDirectory: workingDirectory,
      timeout: timeout,
      cancelSignal: cancelSignal,
    );
    return CheckpointExecResult(
      stdout: res.stdout,
      stderr: res.stderr,
      exitCode: res.exitCode,
      timedOut: res.timedOut,
      canceled: res.canceled,
    );
  }

  @override
  Future<CheckpointRepoDiscovery> discoverRepos({
    Future<void>? cancelSignal,
  }) async {
    final res = await discoverGitReposDetailed(
      _backend,
      _workspace.root,
      cancelSignal: cancelSignal,
    );
    return CheckpointRepoDiscovery(
      roots: res.roots,
      truncated: res.truncated,
      physicalRoot: res.physicalRoot,
    );
  }
}

/// 将 [WorkspaceBackend]（SAF / PRoot / SSH）适配为写前账本读写目标。
class _WorkspaceBackendFileLedgerTarget implements FileLedgerWorkspaceTarget {
  const _WorkspaceBackendFileLedgerTarget(this._workspace, this._backend);

  final Workspace _workspace;
  final WorkspaceBackend _backend;

  static const String _kSafRelPrefix = 'saf-rel:';

  bool get _isSaf => _workspace.root.contains('://');

  @override
  String get workspaceId => _workspace.id;

  @override
  String get workspaceRoot => _workspace.root;

  @override
  bool get canWrite => _backend.capabilities.canWrite;

  String _toPosixAbs(String rawPath) {
    final norm = p.posix.normalize(rawPath.trim().replaceAll('\\', '/'));
    if (p.posix.isAbsolute(norm) || RegExp(r'^[A-Za-z]:/').hasMatch(norm)) {
      return norm;
    }
    return p.posix.normalize(p.posix.join(_workspace.root, norm));
  }

  String _displayPosix(String absPath) {
    final root = p.posix.normalize(_workspace.root);
    final prefix = root.endsWith('/') ? root : '$root/';
    return absPath.startsWith(prefix)
        ? absPath.substring(prefix.length)
        : absPath;
  }

  Future<WorkspaceEntry?> _findSafRelative(String relPath) async {
    final segments = [
      for (final s in relPath.replaceAll('\\', '/').split('/'))
        if (s.isNotEmpty && s != '.') s,
    ];
    if (segments.isEmpty) {
      try {
        return await _backend.getFileInfo(_workspace.root);
      } catch (_) {
        return null;
      }
    }
    var cur = _workspace.root;
    WorkspaceEntry? found;
    for (var i = 0; i < segments.length; i++) {
      final list = await _backend.listDir(cur);
      final match = list.where((e) => e.name == segments[i]).firstOrNull;
      if (match == null) return null;
      found = match;
      if (i < segments.length - 1) {
        if (!match.isDirectory) return null;
        cur = match.path;
      }
    }
    return found;
  }

  Future<(String parentUri, String name)> _ensureSafParent(
    String relPath,
  ) async {
    final segments = [
      for (final s in relPath.replaceAll('\\', '/').split('/'))
        if (s.isNotEmpty && s != '.') s,
    ];
    if (segments.isEmpty) {
      throw StateError('无效的 SAF 相对路径：$relPath');
    }
    var cur = _workspace.root;
    for (var i = 0; i < segments.length - 1; i++) {
      final seg = segments[i];
      final list = await _backend.listDir(cur);
      final match = list.where((e) => e.name == seg).firstOrNull;
      if (match != null) {
        cur = match.path;
      } else {
        cur = await _backend.createDirectory(cur, seg);
      }
    }
    return (cur, segments.last);
  }

  Future<void> _ensurePosixParent(String absPath) async {
    final dir = p.posix.dirname(absPath);
    if (dir.isEmpty || dir == '/' || dir == '.') return;
    try {
      await _backend.getFileInfo(dir);
      return;
    } catch (_) {}
    final parent = p.posix.dirname(dir);
    final name = p.posix.basename(dir);
    await _ensurePosixParent(dir);
    await _backend.createDirectory(parent, name, recursive: true);
  }

  @override
  Future<FileLedgerStat> stat(String rawPath) async {
    if (_isSaf) {
      if (rawPath.startsWith(_kSafRelPrefix)) {
        final rel = rawPath.substring(_kSafRelPrefix.length);
        final found = await _findSafRelative(rel);
        if (found == null) {
          return FileLedgerStat(key: rawPath, displayPath: rel, exists: false);
        }
        return FileLedgerStat(
          key: found.path,
          displayPath: rel,
          exists: true,
          isDirectory: found.isDirectory,
          size: found.size,
        );
      }
      if (rawPath.contains('://')) {
        try {
          final info = await _backend.getFileInfo(rawPath);
          return FileLedgerStat(
            key: info.path,
            displayPath: info.name,
            exists: true,
            isDirectory: info.isDirectory,
            size: info.size,
          );
        } catch (_) {
          return FileLedgerStat(
            key: rawPath,
            displayPath: rawPath,
            exists: false,
          );
        }
      }
      final normalizedRel = rawPath.replaceAll('\\', '/');
      final found = await _findSafRelative(normalizedRel);
      final relKey = '$_kSafRelPrefix$normalizedRel';
      if (found == null) {
        return FileLedgerStat(
          key: relKey,
          displayPath: normalizedRel,
          exists: false,
        );
      }
      // SAF 下对相对路径始终以 `saf-rel:` 作规范键，确保文件被删除或为二进制
      // （如 .pptx）时回滚仍能按父目录重建或删旧重建，不因旧 content:// URI 失效报错。
      return FileLedgerStat(
        key: relKey,
        displayPath: normalizedRel,
        exists: true,
        isDirectory: found.isDirectory,
        size: found.size,
      );
    }

    final abs = _toPosixAbs(rawPath);
    final display = _displayPosix(abs);
    try {
      final info = await _backend.getFileInfo(abs);
      return FileLedgerStat(
        key: abs,
        displayPath: display,
        exists: true,
        isDirectory: info.isDirectory,
        size: info.size,
      );
    } catch (_) {
      return FileLedgerStat(key: abs, displayPath: display, exists: false);
    }
  }

  @override
  Future<Uint8List?> readBytes(String key) async {
    if (key.startsWith(_kSafRelPrefix)) {
      final found = await _findSafRelative(
        key.substring(_kSafRelPrefix.length),
      );
      if (found == null || found.isDirectory) return null;
      return Uint8List.fromList(await _backend.readFileBytes(found.path));
    }
    try {
      return Uint8List.fromList(await _backend.readFileBytes(key));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> writeBytes(String key, Uint8List bytes) async {
    final isBinary = FileLedgerCheckpointBackend.isBinaryBytes(bytes);
    if (_isSaf) {
      if (key.startsWith(_kSafRelPrefix)) {
        final rel = key.substring(_kSafRelPrefix.length);
        final (parentUri, name) = await _ensureSafParent(rel);
        final siblings = await _backend.listDir(parentUri);
        final existing = siblings.where((e) => e.name == name).firstOrNull;
        if (existing != null) {
          if (!isBinary) {
            await _backend.writeFile(existing.path, utf8.decode(bytes));
            return;
          }
          await _backend.delete(existing.path);
        }
        await _backend.createFileBytes(parentUri, name, bytes);
        return;
      }
      if (!isBinary) {
        await _backend.writeFile(key, utf8.decode(bytes));
        return;
      }
      throw StateError('SAF 模式下覆盖已有二进制 URI 需要相对路径信息，无法原地覆写');
    }

    final abs = _toPosixAbs(key);
    final exists = (await stat(abs)).exists;
    if (exists && !isBinary) {
      await _backend.writeFile(abs, utf8.decode(bytes));
      return;
    }
    if (exists) {
      await _backend.delete(abs);
    } else {
      await _ensurePosixParent(abs);
    }
    await _backend.createFileBytes(
      p.posix.dirname(abs),
      p.posix.basename(abs),
      bytes,
    );
  }

  @override
  Future<void> deleteEntry(String key, {bool isDirectory = false}) async {
    if (_isSaf && key.startsWith(_kSafRelPrefix)) {
      final found = await _findSafRelative(
        key.substring(_kSafRelPrefix.length),
      );
      if (found == null) return;
      await _backend.delete(
        found.path,
        isDirectory: found.isDirectory,
        recursive: found.isDirectory,
      );
      return;
    }
    await _backend.delete(
      key,
      isDirectory: isDirectory,
      recursive: isDirectory,
    );
  }

  @override
  Future<void> createDir(String key) async {
    if (_isSaf && key.startsWith(_kSafRelPrefix)) {
      final rel = key.substring(_kSafRelPrefix.length);
      final (parentUri, name) = await _ensureSafParent(rel);
      final siblings = await _backend.listDir(parentUri);
      if (!siblings.any((e) => e.name == name)) {
        await _backend.createDirectory(parentUri, name);
      }
      return;
    }
    final abs = _toPosixAbs(key);
    await _ensurePosixParent(abs);
    await _backend.createDirectory(
      p.posix.dirname(abs),
      p.posix.basename(abs),
      recursive: true,
    );
  }

  @override
  Future<void> moveEntry(String fromKey, String toKey) async {
    if (_isSaf) {
      final fromStat = await stat(fromKey);
      if (!fromStat.exists) return;
      if (toKey.startsWith(_kSafRelPrefix)) {
        final rel = toKey.substring(_kSafRelPrefix.length);
        final (parentUri, name) = await _ensureSafParent(rel);
        final moved = await _backend.move(fromStat.key, parentUri);
        final movedInfo = await _backend.getFileInfo(moved);
        if (movedInfo.name != name) {
          await _backend.rename(moved, name);
        }
        return;
      }
      final bytes = await readBytes(fromStat.key);
      if (bytes != null) {
        await writeBytes(toKey, bytes);
        await deleteEntry(fromStat.key);
      }
      return;
    }

    final fromAbs = _toPosixAbs(fromKey);
    final toAbs = _toPosixAbs(toKey);
    final fromDir = p.posix.dirname(fromAbs);
    final toDir = p.posix.dirname(toAbs);
    final fromName = p.posix.basename(fromAbs);
    final toName = p.posix.basename(toAbs);
    await _ensurePosixParent(toAbs);
    if (fromDir == toDir) {
      await _backend.rename(fromAbs, toName);
      return;
    }
    final moved = await _backend.move(fromAbs, toDir);
    if (fromName != toName) {
      await _backend.rename(moved, toName);
    }
  }
}
