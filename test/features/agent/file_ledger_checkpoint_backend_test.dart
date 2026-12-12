import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:aetherlink_flutter/features/agent/data/file_ledger_checkpoint_backend.dart';
import 'package:aetherlink_flutter/features/agent/data/hybrid_checkpoint_backend.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_backend.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_models.dart';
import 'package:aetherlink_flutter/features/workspace/application/workspace_file_history.dart';

/// 基于真实临时目录的 [FileLedgerWorkspaceTarget] 实现，覆盖完整文件系统读写。
class _LocalDirLedgerTarget implements FileLedgerWorkspaceTarget {
  _LocalDirLedgerTarget(this.rootDir);

  final Directory rootDir;

  @override
  String get workspaceId => 'ws-saf';

  @override
  String get workspaceRoot => rootDir.path.replaceAll('\\', '/');

  @override
  bool get canWrite => true;

  String _abs(String raw) {
    final norm = raw.replaceAll('\\', '/');
    if (p.isAbsolute(raw)) return p.normalize(raw);
    return p.normalize(p.join(rootDir.path, norm));
  }

  String _rel(String abs) {
    final r = p.relative(abs, from: rootDir.path).replaceAll('\\', '/');
    return r;
  }

  @override
  Future<FileLedgerStat> stat(String rawPath) async {
    final abs = _abs(rawPath);
    final rel = _rel(abs);
    final type = FileSystemEntity.typeSync(abs);
    if (type == FileSystemEntityType.notFound) {
      return FileLedgerStat(key: abs, displayPath: rel, exists: false);
    }
    if (type == FileSystemEntityType.directory) {
      return FileLedgerStat(
        key: abs,
        displayPath: rel,
        exists: true,
        isDirectory: true,
      );
    }
    return FileLedgerStat(
      key: abs,
      displayPath: rel,
      exists: true,
      size: File(abs).lengthSync(),
    );
  }

  @override
  Future<Uint8List?> readBytes(String key) async {
    final f = File(key);
    if (!await f.exists()) return null;
    return await f.readAsBytes();
  }

  @override
  Future<void> writeBytes(String key, Uint8List bytes) async {
    final f = File(key);
    await f.parent.create(recursive: true);
    await f.writeAsBytes(bytes, flush: true);
  }

  @override
  Future<void> deleteEntry(String key, {bool isDirectory = false}) async {
    if (isDirectory) {
      final d = Directory(key);
      if (await d.exists()) await d.delete(recursive: true);
    } else {
      final f = File(key);
      if (await f.exists()) await f.delete();
    }
  }

  @override
  Future<void> createDir(String key) async {
    await Directory(key).create(recursive: true);
  }

  @override
  Future<void> moveEntry(String fromKey, String toKey) async {
    final dst = File(toKey);
    await dst.parent.create(recursive: true);
    await File(fromKey).rename(toKey);
  }
}

class _StubGitBackend implements AgentCheckpointBackend {
  _StubGitBackend({required this.result});

  final AgentCheckpointResult result;
  int createCalls = 0;
  int previewCalls = 0;
  int rollbackCalls = 0;
  int cleanupCalls = 0;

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
    createCalls++;
    return result;
  }

  @override
  Future<CheckpointPreviewResult> previewRollback({
    required String? workspaceId,
    required Map<String, String> commits,
    Map<String, List<String>> skippedFiles = const {},
    Future<void>? cancelSignal,
  }) async {
    previewCalls++;
    return const CheckpointPreviewResult(files: []);
  }

  @override
  Future<String> loadFileDiff({
    required String? workspaceId,
    required Map<String, String> commits,
    required RollbackFileChange file,
    Future<void>? cancelSignal,
  }) async => 'git-diff';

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
    rollbackCalls++;
    return const AgentRollbackResult(safetyCommits: {'/r': 's'}, files: []);
  }

  @override
  Future<void> pruneUnreferencedRefs({
    required String taskId,
    required String? workspaceId,
    required Map<String, Set<String>> keepCommitsByRepo,
    Future<void>? cancelSignal,
  }) async {}

  @override
  Future<void> cleanupTasks({
    required String? workspaceId,
    required List<String> taskIds,
    Iterable<String> knownRepoRoots = const [],
    Future<void>? cancelSignal,
  }) async {
    cleanupCalls++;
  }

  @override
  void invalidateCache([String? workspaceId]) {}
}

void main() {
  group('FileLedgerCheckpointBackend 四态 + 二进制 + Pin 保护端到端验证', () {
    late Directory wsDir;
    late Directory storeDir;
    late _LocalDirLedgerTarget target;
    late FileLedgerCheckpointBackend backend;

    setUp(() async {
      wsDir = await Directory.systemTemp.createTemp('aether_ledger_ws_');
      storeDir = await Directory.systemTemp.createTemp('aether_ledger_store_');
      target = _LocalDirLedgerTarget(wsDir);
      backend = FileLedgerCheckpointBackend(
        resolveTarget: (_) async => (target: target, unavailableReason: null),
        resolveStoreDir: (_) async => storeDir,
        maxFileBytes: 1024,
      );
    });

    tearDown(() async {
      try {
        await wsDir.delete(recursive: true);
      } catch (_) {}
      try {
        await storeDir.delete(recursive: true);
      } catch (_) {}
    });

    test('支持 created/modified/deleted/moved 四态、原始二进制与对称安全账本撤销', () async {
      // 准备初始工作区：文本文件、原始二进制 pptx 字节、将被删除的文件、将被移动的文件。
      final textFile = File(p.join(wsDir.path, 'notes.txt'))
        ..writeAsStringSync('hello\nold\n');
      final origBinary = Uint8List.fromList([
        0x50,
        0x4B,
        0x03,
        0x04,
        0x00,
        1,
        2,
      ]);
      final binFile = File(p.join(wsDir.path, 'deck.pptx'))
        ..writeAsBytesSync(origBinary);
      final delFile = File(p.join(wsDir.path, 'to_delete.txt'))
        ..writeAsStringSync('restore me\n');
      final moveSrc = File(p.join(wsDir.path, 'old_name.txt'))
        ..writeAsStringSync('moved body\n');
      final bigFile = File(p.join(wsDir.path, 'huge.bin'))
        ..writeAsBytesSync(List<int>.filled(2048, 9));

      // 同轮内依次对不同文件做写前快照并增量合并到同一个 ledgerId：
      // 1) modified 文本
      final r1 = await backend.createCheckpoint(
        taskId: 't1',
        workspaceId: 'ws-saf',
        targetPaths: const ['notes.txt'],
        toolName: 'edit',
      );
      final ledgerId = r1.commits![kFileLedgerRepoKey]!;
      textFile.writeAsStringSync('hello\nnew\nextra\n');

      // 再次编辑 notes.txt：必须保留最初的 old 内容而不被 v1 覆盖！
      await backend.createCheckpoint(
        taskId: 't1',
        workspaceId: 'ws-saf',
        targetPaths: const ['notes.txt'],
        existingLedgerId: ledgerId,
        toolName: 'edit',
      );
      textFile.writeAsStringSync('hello\nnewest\n');

      // 2) modified 二进制文件
      await backend.createCheckpoint(
        taskId: 't1',
        workspaceId: 'ws-saf',
        targetPaths: const ['deck.pptx'],
        existingLedgerId: ledgerId,
        toolName: 'pptx_render',
      );
      binFile.writeAsBytesSync(Uint8List.fromList([0x50, 0x4B, 0x00, 99, 88]));

      // 3) created 新建文件
      await backend.createCheckpoint(
        taskId: 't1',
        workspaceId: 'ws-saf',
        targetPaths: const ['created.md'],
        existingLedgerId: ledgerId,
        toolName: 'write',
      );
      File(p.join(wsDir.path, 'created.md')).writeAsStringSync('# new\n');

      // 4) deleted 删除文件
      await backend.createCheckpoint(
        taskId: 't1',
        workspaceId: 'ws-saf',
        targetPaths: const ['to_delete.txt'],
        existingLedgerId: ledgerId,
        toolName: 'delete_file',
      );
      delFile.deleteSync();

      // 5) moved 移动文件
      await backend.createCheckpoint(
        taskId: 't1',
        workspaceId: 'ws-saf',
        targetPaths: const ['old_name.txt', 'sub/new_name.txt'],
        existingLedgerId: ledgerId,
        toolName: 'move',
        toolArgsJson: jsonEncode({
          'source_path': 'old_name.txt',
          'destination_path': 'sub',
          'new_name': 'new_name.txt',
        }),
      );
      Directory(p.join(wsDir.path, 'sub')).createSync(recursive: true);
      moveSrc.renameSync(p.join(wsDir.path, 'sub', 'new_name.txt'));

      // 6) 超大文件跳过保护
      final rBig = await backend.createCheckpoint(
        taskId: 't1',
        workspaceId: 'ws-saf',
        targetPaths: const ['huge.bin'],
        existingLedgerId: ledgerId,
        toolName: 'write',
      );
      expect(rBig.skippedFiles[kFileLedgerRepoKey], ['huge.bin']);

      // 预览差异 + 文本/二进制 Diff 校验
      final commits = {kFileLedgerRepoKey: ledgerId};
      final preview = await backend.previewRollback(
        workspaceId: 'ws-saf',
        commits: commits,
      );
      expect(preview.files.map((f) => (f.path, f.kind)).toSet(), {
        ('created.md', RollbackFileKind.added),
        ('deck.pptx', RollbackFileKind.modified),
        ('notes.txt', RollbackFileKind.modified),
        ('sub/new_name.txt', RollbackFileKind.modified),
        ('to_delete.txt', RollbackFileKind.deleted),
      });

      final notesDiff = await backend.loadFileDiff(
        workspaceId: 'ws-saf',
        commits: commits,
        file: preview.files.firstWhere((f) => f.path == 'notes.txt'),
      );
      expect(notesDiff, contains('-old'));
      expect(notesDiff, contains('+newest'));

      final binDiff = await backend.loadFileDiff(
        workspaceId: 'ws-saf',
        commits: commits,
        file: preview.files.firstWhere((f) => f.path == 'deck.pptx'),
      );
      expect(binDiff, contains('二进制文件'));

      // 选择性单文件回滚：先仅还原 notes.txt，其余文件保持修改态。
      final partial = await backend.rollback(
        taskId: 't1',
        workspaceId: 'ws-saf',
        commits: commits,
        selectedFilesByRepo: const {
          kFileLedgerRepoKey: ['notes.txt'],
        },
      );
      expect(partial.files.map((f) => f.path), ['notes.txt']);
      expect(textFile.readAsStringSync(), 'hello\nold\n');
      expect(File(p.join(wsDir.path, 'created.md')).existsSync(), isTrue);

      // 全量回滚其余变更并验证安全账本对称撤销！
      final full = await backend.rollback(
        taskId: 't1',
        workspaceId: 'ws-saf',
        commits: commits,
      );
      expect(binFile.readAsBytesSync(), origBinary);
      expect(File(p.join(wsDir.path, 'created.md')).existsSync(), isFalse);
      expect(delFile.readAsStringSync(), 'restore me\n');
      expect(
        File(p.join(wsDir.path, 'old_name.txt')).readAsStringSync(),
        'moved body\n',
      );
      expect(
        File(p.join(wsDir.path, 'sub', 'new_name.txt')).existsSync(),
        isFalse,
      );
      // 大文件完好未受影响
      expect(bigFile.lengthSync(), 2048);

      // 用安全账本撤回刚才的回滚：文件对称回到回滚前状态！
      await backend.rollback(
        taskId: 't1',
        workspaceId: 'ws-saf',
        commits: full.safetyCommits,
      );
      expect(
        File(p.join(wsDir.path, 'created.md')).readAsStringSync(),
        '# new\n',
      );
      expect(delFile.existsSync(), isFalse);
      expect(
        File(p.join(wsDir.path, 'sub', 'new_name.txt')).existsSync(),
        isTrue,
      );
    });

    test('跨轮多账本合并取最早写前状态；清理检查点不误删文件历史对象', () async {
      final f = File(p.join(wsDir.path, 'a.txt'))..writeAsStringSync('v0\n');
      final history = WorkspaceFileHistoryStore(baseDir: storeDir);
      await history.record('other.txt', 'keep-history', source: '编辑器保存');

      // 第 1 轮改 a.txt (v0 -> v1)
      final r1 = await backend.createCheckpoint(
        taskId: 't1',
        workspaceId: 'ws-saf',
        targetPaths: const ['a.txt'],
        toolName: 'edit',
      );
      f.writeAsStringSync('v1\n');

      // 第 2 轮改 a.txt (v1 -> v2) 并新建 b.txt
      final r2 = await backend.createCheckpoint(
        taskId: 't1',
        workspaceId: 'ws-saf',
        targetPaths: const ['a.txt'],
        toolName: 'edit',
      );
      final l2 = r2.commits![kFileLedgerRepoKey]!;
      f.writeAsStringSync('v2\n');
      await backend.createCheckpoint(
        taskId: 't1',
        workspaceId: 'ws-saf',
        targetPaths: const ['b.txt'],
        existingLedgerId: l2,
        toolName: 'write',
      );
      File(p.join(wsDir.path, 'b.txt')).writeAsStringSync('created-in-2\n');

      // 模拟跨轮回滚到第 1 轮（传 ledger1,ledger2）
      final combined = '${r1.commits![kFileLedgerRepoKey]!},$l2';
      await backend.rollback(
        taskId: 't1',
        workspaceId: 'ws-saf',
        commits: {kFileLedgerRepoKey: combined},
      );
      expect(f.readAsStringSync(), 'v0\n');
      expect(File(p.join(wsDir.path, 'b.txt')).existsSync(), isFalse);

      // 统计占用 + 一键清理全部账本：账本清零，但文件历史对象依然完好！
      final beforeClean = await backend.measureStorage('ws-saf');
      expect(beforeClean.ledgerCount, greaterThanOrEqualTo(2));
      expect(beforeClean.totalBytes, greaterThan(0));

      await backend.clearAllLedgers('ws-saf');
      final afterClean = await backend.measureStorage('ws-saf');
      expect(afterClean.ledgerCount, 0);
      final histSnaps = await history.snapshotsFor('other.txt');
      expect(histSnaps, hasLength(1));
      expect(await history.read(histSnaps.single), 'keep-history');
    });
  });

  group('HybridCheckpointBackend 能力路由', () {
    test('Git 不可用（纯 SAF 或无 .git）时自动路由至 FileLedger，预览/回滚按 key 分流', () async {
      final wsDir = await Directory.systemTemp.createTemp('aether_hybrid_ws_');
      final storeDir = await Directory.systemTemp.createTemp(
        'aether_hybrid_store_',
      );
      addTearDown(() async {
        try {
          await wsDir.delete(recursive: true);
          await storeDir.delete(recursive: true);
        } catch (_) {}
      });

      final file = File(p.join(wsDir.path, 'doc.txt'))
        ..writeAsStringSync('orig\n');
      final stubGit = _StubGitBackend(
        result: const AgentCheckpointResult.unavailable(
          '当前工作区为纯 SAF 后端，无法执行 git；检查点仅在 SSH / PRoot 工作区可用',
        ),
      );
      final ledger = FileLedgerCheckpointBackend(
        resolveTarget: (_) async =>
            (target: _LocalDirLedgerTarget(wsDir), unavailableReason: null),
        resolveStoreDir: (_) async => storeDir,
      );
      final hybrid = HybridCheckpointBackend(
        gitBackend: stubGit,
        ledgerBackend: ledger,
      );

      final res = await hybrid.createCheckpoint(
        taskId: 't-saf',
        workspaceId: 'ws-saf',
        targetPaths: const ['doc.txt'],
        toolName: 'edit',
      );
      expect(res.commits, isNotNull);
      expect(res.commits!.containsKey(kFileLedgerRepoKey), isTrue);
      expect(stubGit.createCalls, 1);

      file.writeAsStringSync('edited\n');
      final preview = await hybrid.previewRollback(
        workspaceId: 'ws-saf',
        commits: res.commits!,
      );
      expect(preview.files.map((f) => f.path), ['doc.txt']);
      expect(stubGit.previewCalls, 0);

      await hybrid.rollback(
        taskId: 't-saf',
        workspaceId: 'ws-saf',
        commits: res.commits!,
      );
      expect(file.readAsStringSync(), 'orig\n');
      expect(stubGit.rollbackCalls, 0);

      await hybrid.cleanupTasks(
        workspaceId: 'ws-saf',
        taskIds: const ['t-saf'],
      );
      expect(stubGit.cleanupCalls, 1);
    });
  });
}
