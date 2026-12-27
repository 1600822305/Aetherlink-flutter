import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_backend.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_models.dart';
import 'package:aetherlink_flutter/shared/services/content_addressed_blob_store.dart';

/// 写前账本支持的四类文件变更。
enum FileLedgerOpKind { created, modified, deleted, moved }

/// 写前账本单条记录（JSON 可序列化，覆盖文本与原始二进制文件）。
class FileLedgerEntry {
  const FileLedgerEntry({
    required this.path,
    required this.displayPath,
    required this.kind,
    this.oldHash,
    this.fromPath,
    this.fromDisplayPath,
    this.sourceBackupHash,
    this.isDirectory = false,
    this.skippedOversize = false,
  });

  factory FileLedgerEntry.fromJson(Map<String, dynamic> json) =>
      FileLedgerEntry(
        path: (json['path'] ?? '').toString(),
        displayPath: (json['displayPath'] ?? json['path'] ?? '').toString(),
        kind:
            FileLedgerOpKind.values
                .where((k) => k.name == json['kind'])
                .firstOrNull ??
            FileLedgerOpKind.modified,
        oldHash: json['oldHash'] as String?,
        fromPath: json['fromPath'] as String?,
        fromDisplayPath: json['fromDisplayPath'] as String?,
        sourceBackupHash: json['sourceBackupHash'] as String?,
        isDirectory: json['isDirectory'] as bool? ?? false,
        skippedOversize: json['skippedOversize'] as bool? ?? false,
      );

  /// 规范化后的读写路径（POSIX 绝对路径或 SAF `content://` URI）。
  final String path;

  /// 面向 UI 展示的相对路径或可读文件名。
  final String displayPath;

  final FileLedgerOpKind kind;

  /// `modified` / `deleted` 写前原始字节 sha256；`moved` 时若目标原本已存在则存目标旧字节 sha256。
  final String? oldHash;

  /// `moved` 时的源路径。
  final String? fromPath;
  final String? fromDisplayPath;

  /// `moved` 时顺手备份的源文件 sha256（若移动后目标又被删除仍可完整恢复源内容）。
  final String? sourceBackupHash;

  final bool isDirectory;
  final bool skippedOversize;

  Iterable<String> get referencedHashes => [
    if (oldHash != null && oldHash!.isNotEmpty) oldHash!,
    if (sourceBackupHash != null && sourceBackupHash!.isNotEmpty)
      sourceBackupHash!,
  ];

  Map<String, dynamic> toJson() => {
    'path': path,
    'displayPath': displayPath,
    'kind': kind.name,
    if (oldHash != null) 'oldHash': oldHash,
    if (fromPath != null) 'fromPath': fromPath,
    if (fromDisplayPath != null) 'fromDisplayPath': fromDisplayPath,
    if (sourceBackupHash != null) 'sourceBackupHash': sourceBackupHash,
    if (isDirectory) 'isDirectory': true,
    if (skippedOversize) 'skippedOversize': true,
  };
}

/// 工作区单个路径的探测结果（由 app/di 适配 WorkspaceBackend 提供）。
class FileLedgerStat {
  const FileLedgerStat({
    required this.key,
    required this.displayPath,
    required this.exists,
    this.isDirectory = false,
    this.size = 0,
  });

  final String key;
  final String displayPath;
  final bool exists;
  final bool isDirectory;
  final int size;
}

/// 非 Git / SAF 工作区文件读写抽象（解耦 `workspace` feature，便于纯 Dart 单测）。
abstract class FileLedgerWorkspaceTarget {
  String get workspaceId;
  String get workspaceRoot;
  bool get canWrite;

  Future<FileLedgerStat> stat(String rawPath);
  Future<Uint8List?> readBytes(String key);
  Future<void> writeBytes(String key, Uint8List bytes);
  Future<void> deleteEntry(String key, {bool isDirectory = false});
  Future<void> createDir(String key);
  Future<void> moveEntry(String fromKey, String toKey);
}

typedef FileLedgerTargetResolver =
    Future<({FileLedgerWorkspaceTarget? target, String? unavailableReason})>
    Function(String? workspaceId);

typedef FileLedgerStoreDirResolver =
    Future<Directory> Function(String workspaceId);

/// 工具级写前账本检查点后端（覆盖纯 SAF 与无 `.git` 工作区）：
///
/// - 复用 `<appSupport>/file_history/<workspaceId>` 下的 [ContentAddressedBlobStore]，
///   通过 owner pin 防止文件历史 30 份滚动裁剪误删活跃检查点对象；
/// - 支持原始 `Uint8List` 二进制字节（上限 10MB），覆盖 `pptx_*` 等二进制写工具；
/// - 完整建模 `created` / `modified` / `deleted` / `moved` 四类变更，支持跨轮最早写前合并、
///   选择性单文件回滚、回滚前对称安全账本与文本/二进制 Diff 预览。
class FileLedgerCheckpointBackend implements AgentCheckpointBackend {
  FileLedgerCheckpointBackend({
    required FileLedgerTargetResolver resolveTarget,
    required FileLedgerStoreDirResolver resolveStoreDir,
    Future<Set<String>> Function(Directory baseDir)? readHistoryLiveHashes,
    int maxFileBytes = kMaxCheckpointFileBytes,
    DateTime Function()? now,
  }) : _resolveTarget = resolveTarget,
       _resolveStoreDir = resolveStoreDir,
       _readHistoryLiveHashes =
           readHistoryLiveHashes ?? _defaultHistoryLiveHashes,
       _maxFileBytes = maxFileBytes,
       _now = now ?? DateTime.now;

  final FileLedgerTargetResolver _resolveTarget;
  final FileLedgerStoreDirResolver _resolveStoreDir;
  final Future<Set<String>> Function(Directory baseDir) _readHistoryLiveHashes;
  final int _maxFileBytes;
  final DateTime Function() _now;
  int _idSeq = 0;

  static const String kLedgerRepoDisplayName = '文件账本';

  static String safeTaskKey(String taskId) =>
      taskId.replaceAll(RegExp(r'[^\w-]'), '_');

  static String pinOwnerFor(String safeTask, String ledgerId) =>
      'ckpt:$safeTask:$ledgerId';

  static String pinPrefixForTask(String safeTask) => 'ckpt:$safeTask:';

  static String _pinPrefixAll() => 'ckpt:';

  /// 默认从同目录下的 `index.json` 读取工作区文件历史仍在引用的 hash，
  /// 保证清理检查点 pin 后孤儿回收绝不误删编辑器文件历史对象。
  static Future<Set<String>> _defaultHistoryLiveHashes(
    Directory baseDir,
  ) async {
    final indexFile = File(p.join(baseDir.path, 'index.json'));
    try {
      if (!await indexFile.exists()) return const {};
      final decoded = jsonDecode(await indexFile.readAsString());
      if (decoded is! List) return const {};
      return {
        for (final item in decoded)
          if (item is Map<String, dynamic> &&
              item['hash'] is String &&
              (item['hash'] as String).isNotEmpty)
            item['hash'] as String,
      };
    } catch (_) {
      return const {};
    }
  }

  Directory _ledgersRoot(Directory baseDir) =>
      Directory(p.join(baseDir.path, 'ledgers'));

  Directory _taskLedgerDir(Directory baseDir, String safeTask) =>
      Directory(p.join(baseDir.path, 'ledgers', safeTask));

  File _ledgerFile(Directory baseDir, String safeTask, String ledgerId) =>
      File(p.join(baseDir.path, 'ledgers', safeTask, '$ledgerId.json'));

  String _nextLedgerId() =>
      'ledger-${_now().millisecondsSinceEpoch}-${_idSeq++}';

  Future<List<FileLedgerEntry>?> _readLedgerById(
    Directory baseDir,
    String ledgerId, {
    String? preferredSafeTask,
  }) async {
    if (preferredSafeTask != null) {
      final f = _ledgerFile(baseDir, preferredSafeTask, ledgerId);
      if (await f.exists()) return _decodeLedgerFile(f);
    }
    final root = _ledgersRoot(baseDir);
    if (!await root.exists()) return null;
    File? found;
    try {
      await for (final entity in root.list()) {
        if (entity is! Directory) continue;
        final candidate = File(p.join(entity.path, '$ledgerId.json'));
        if (await candidate.exists()) {
          found = candidate;
          break;
        }
      }
    } catch (_) {}
    // 解码放在 try 外：账本损坏要带着原因抛出，不能当成「不存在」。
    return found == null ? null : _decodeLedgerFile(found);
  }

  Future<List<FileLedgerEntry>> _decodeLedgerFile(File file) async {
    final raw = jsonDecode(await file.readAsString());
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is Map<String, dynamic>) FileLedgerEntry.fromJson(item),
    ];
  }

  Future<void> _writeLedger(
    Directory baseDir,
    ContentAddressedBlobStore blobs,
    String safeTask,
    String ledgerId,
    List<FileLedgerEntry> entries,
  ) async {
    final dir = _taskLedgerDir(baseDir, safeTask);
    await dir.create(recursive: true);
    final file = _ledgerFile(baseDir, safeTask, ledgerId);
    await file.writeAsString(
      jsonEncode([for (final e in entries) e.toJson()]),
      flush: true,
    );
    final hashes = {for (final e in entries) ...e.referencedHashes};
    if (hashes.isNotEmpty) {
      await blobs.pin(pinOwnerFor(safeTask, ledgerId), hashes);
    }
  }

  /// 按时间顺序合并多个跨轮账本，对每个路径保留**区间内最早一次**写前记录。
  static List<FileLedgerEntry> mergeLedgerEntries(
    List<List<FileLedgerEntry>> orderedLedgers,
  ) {
    final byPath = <String, FileLedgerEntry>{};
    for (final entries in orderedLedgers) {
      for (final entry in entries) {
        if (entry.kind == FileLedgerOpKind.moved && entry.fromPath != null) {
          final srcPrev = byPath[entry.fromPath!];
          if (srcPrev != null && srcPrev.kind == FileLedgerOpKind.created) {
            // 区间内新建的文件又被移走：回滚只需删除新位置，无需移回不存在的源位置。
            byPath.remove(entry.fromPath!);
            byPath.putIfAbsent(
              entry.path,
              () => FileLedgerEntry(
                path: entry.path,
                displayPath: entry.displayPath,
                kind: entry.oldHash != null
                    ? FileLedgerOpKind.modified
                    : FileLedgerOpKind.created,
                oldHash: entry.oldHash,
                isDirectory: entry.isDirectory,
              ),
            );
            continue;
          }
        }
        byPath.putIfAbsent(entry.path, () => entry);
      }
    }
    return byPath.values.toList();
  }

  static List<String> parseLedgerIds(String raw) => [
    for (final part in raw.split(','))
      if (part.trim().isNotEmpty) part.trim(),
  ];

  static bool isBinaryBytes(Uint8List bytes) {
    final limit = bytes.length < 8192 ? bytes.length : 8192;
    for (var i = 0; i < limit; i++) {
      if (bytes[i] == 0) return true;
    }
    try {
      utf8.decode(bytes);
      return false;
    } catch (_) {
      return true;
    }
  }

  static int _countLines(String text) {
    if (text.isEmpty) return 0;
    final norm = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final lines = norm.split('\n');
    if (lines.isNotEmpty && lines.last.isEmpty && norm.endsWith('\n')) {
      return lines.length - 1;
    }
    return lines.length;
  }

  static (int? insertions, int? deletions) _lineDiffCounts(
    Uint8List? beforeBytes,
    Uint8List? afterBytes,
  ) {
    if ((beforeBytes != null && isBinaryBytes(beforeBytes)) ||
        (afterBytes != null && isBinaryBytes(afterBytes))) {
      return (null, null);
    }
    final before = beforeBytes == null ? '' : utf8.decode(beforeBytes);
    final after = afterBytes == null ? '' : utf8.decode(afterBytes);
    if (before.isEmpty) return (_countLines(after), 0);
    if (after.isEmpty) return (0, _countLines(before));

    final a = before.replaceAll('\r\n', '\n').split('\n');
    final b = after.replaceAll('\r\n', '\n').split('\n');
    final aCounts = <String, int>{};
    for (final line in a) {
      aCounts[line] = (aCounts[line] ?? 0) + 1;
    }
    var common = 0;
    for (final line in b) {
      final left = aCounts[line] ?? 0;
      if (left > 0) {
        common++;
        aCounts[line] = left - 1;
      }
    }
    return (b.length - common, a.length - common);
  }

  static String formatTextDiff({
    required String path,
    required Uint8List? beforeBytes,
    required Uint8List? afterBytes,
    int maxLines = 200,
  }) {
    if ((beforeBytes != null && isBinaryBytes(beforeBytes)) ||
        (afterBytes != null && isBinaryBytes(afterBytes))) {
      return '（二进制文件，不支持逐行 diff 预览）';
    }
    final before = beforeBytes == null ? null : utf8.decode(beforeBytes);
    final after = afterBytes == null ? null : utf8.decode(afterBytes);

    List<String> splitLines(String text) {
      if (text.isEmpty) return const [];
      final norm = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
      final list = norm.split('\n');
      if (list.isNotEmpty && list.last.isEmpty && norm.endsWith('\n')) {
        list.removeLast();
      }
      return list;
    }

    if (before == null && after != null) {
      final lines = splitLines(after);
      final shown = lines.length > maxLines
          ? lines.sublist(0, maxLines)
          : lines;
      final buf = StringBuffer()
        ..writeln('--- /dev/null')
        ..writeln('+++ b/$path')
        ..writeln('@@ -0,0 +1,${shown.length} @@');
      for (final l in shown) {
        buf.writeln('+$l');
      }
      if (lines.length > maxLines) {
        buf.write('…（文件较大，仅展示前 $maxLines 行）');
      }
      return buf.toString().trimRight();
    }
    if (before != null && after == null) {
      final lines = splitLines(before);
      final shown = lines.length > maxLines
          ? lines.sublist(0, maxLines)
          : lines;
      final buf = StringBuffer()
        ..writeln('--- a/$path')
        ..writeln('+++ /dev/null')
        ..writeln('@@ -1,${shown.length} +0,0 @@');
      for (final l in shown) {
        buf.writeln('-$l');
      }
      if (lines.length > maxLines) {
        buf.write('…（文件较大，仅展示前 $maxLines 行）');
      }
      return buf.toString().trimRight();
    }
    final oldLines = splitLines(before ?? '');
    final newLines = splitLines(after ?? '');
    // 找公共前后缀，精准展示变化区间。
    var prefix = 0;
    while (prefix < oldLines.length &&
        prefix < newLines.length &&
        oldLines[prefix] == newLines[prefix]) {
      prefix++;
    }
    var suffix = 0;
    while (suffix < oldLines.length - prefix &&
        suffix < newLines.length - prefix &&
        oldLines[oldLines.length - 1 - suffix] ==
            newLines[newLines.length - 1 - suffix]) {
      suffix++;
    }
    final oldChanged = oldLines.sublist(prefix, oldLines.length - suffix);
    final newChanged = newLines.sublist(prefix, newLines.length - suffix);
    if (oldChanged.isEmpty && newChanged.isEmpty) return '';

    final buf = StringBuffer()
      ..writeln('--- a/$path')
      ..writeln('+++ b/$path')
      ..writeln(
        '@@ -${prefix + 1},${oldChanged.length} +${prefix + 1},${newChanged.length} @@',
      );
    var emitted = 0;
    for (final l in oldChanged) {
      if (emitted >= maxLines) break;
      buf.writeln('-$l');
      emitted++;
    }
    for (final l in newChanged) {
      if (emitted >= maxLines) break;
      buf.writeln('+$l');
      emitted++;
    }
    if (oldChanged.length + newChanged.length > maxLines) {
      buf.write('…（差异较长，仅展示前 $maxLines 行）');
    }
    return buf.toString().trimRight();
  }

  ({String? source, String? dest}) _extractMovePaths(
    String? argsJson,
    List<String> targetPaths,
  ) {
    if (argsJson != null && argsJson.isNotEmpty) {
      try {
        final decoded = jsonDecode(argsJson);
        if (decoded is Map<String, dynamic>) {
          final src =
              (decoded['source_path'] as String?)?.trim() ??
              (decoded['path'] as String?)?.trim();
          final destDir = (decoded['destination_path'] as String?)?.trim();
          final newName = (decoded['new_name'] as String?)?.trim();
          if (src != null && src.isNotEmpty) {
            String? dest;
            if (destDir != null &&
                destDir.isNotEmpty &&
                !destDir.contains('://')) {
              final name = (newName != null && newName.isNotEmpty)
                  ? newName
                  : p.posix.basename(src);
              dest = p.posix.join(destDir, name);
            } else if (newName != null &&
                newName.isNotEmpty &&
                !src.contains('://')) {
              dest = p.posix.join(p.posix.dirname(src), newName);
            }
            if (dest != null && dest.isNotEmpty) {
              return (source: src, dest: dest);
            }
          }
        }
      } catch (_) {}
    }
    if (targetPaths.length >= 2) {
      return (source: targetPaths[0], dest: targetPaths[1]);
    }
    return (source: null, dest: null);
  }

  // ---------------------------------------------------------------------------
  // AgentCheckpointBackend 实现
  // ---------------------------------------------------------------------------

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
    final resolved = await _resolveTarget(workspaceId);
    if (resolved.unavailableReason != null || resolved.target == null) {
      return AgentCheckpointResult.unavailable(
        resolved.unavailableReason ?? '绑定的工作区不可用（未绑定或已被移除）',
      );
    }
    final target = resolved.target!;
    if (!target.canWrite) {
      return const AgentCheckpointResult.unavailable('当前工作区为只读后端，无需文件检查点');
    }
    if (targetPaths == null || targetPaths.isEmpty) {
      return const AgentCheckpointResult.unavailable(
        '当前非 Git 工作区仅对文件编辑工具启用写前账本；初始化 Git 后可保护终端命令',
      );
    }

    final baseDir = await _resolveStoreDir(target.workspaceId);
    final blobs = ContentAddressedBlobStore(baseDir: baseDir);
    final safeTask = safeTaskKey(taskId);
    final ledgerId = (existingLedgerId != null && existingLedgerId.isNotEmpty)
        ? existingLedgerId
        : _nextLedgerId();

    final existing = existingLedgerId != null && existingLedgerId.isNotEmpty
        ? (await _readLedgerById(
                baseDir,
                ledgerId,
                preferredSafeTask: safeTask,
              ) ??
              const <FileLedgerEntry>[])
        : const <FileLedgerEntry>[];
    final entries = [...existing];
    final recordedKeys = <String>{for (final e in entries) e.path};
    final skipped = <String>[];
    var changed = false;

    if (toolName == 'move') {
      final move = _extractMovePaths(toolArgsJson, targetPaths);
      if (move.source != null && move.dest != null) {
        final srcStat = await target.stat(move.source!);
        final dstStat = await target.stat(move.dest!);
        if (recordedKeys.add(dstStat.key)) {
          String? dstOldHash;
          String? srcBackupHash;
          var oversize = false;
          if (dstStat.exists && !dstStat.isDirectory) {
            if (dstStat.size > _maxFileBytes) {
              oversize = true;
              skipped.add(dstStat.displayPath);
            } else {
              final bytes = await target.readBytes(dstStat.key);
              if (bytes != null) {
                dstOldHash = await blobs.putBytes(
                  bytes,
                  maxBytes: _maxFileBytes,
                );
                if (dstOldHash == null) {
                  oversize = true;
                  skipped.add(dstStat.displayPath);
                }
              }
            }
          }
          if (srcStat.exists &&
              !srcStat.isDirectory &&
              srcStat.size <= _maxFileBytes) {
            final srcBytes = await target.readBytes(srcStat.key);
            if (srcBytes != null) {
              srcBackupHash = await blobs.putBytes(
                srcBytes,
                maxBytes: _maxFileBytes,
              );
            }
          }
          entries.add(
            FileLedgerEntry(
              path: dstStat.key,
              displayPath: dstStat.displayPath,
              kind: FileLedgerOpKind.moved,
              fromPath: srcStat.key,
              fromDisplayPath: srcStat.displayPath,
              oldHash: dstOldHash,
              sourceBackupHash: srcBackupHash,
              isDirectory: srcStat.isDirectory,
              skippedOversize: oversize,
            ),
          );
          changed = true;
        }
      }
    } else {
      for (final rawPath in targetPaths) {
        final st = await target.stat(rawPath);
        if (!recordedKeys.add(st.key)) continue;

        if (toolName == 'delete_file') {
          if (!st.exists) continue;
          if (st.isDirectory) {
            entries.add(
              FileLedgerEntry(
                path: st.key,
                displayPath: st.displayPath,
                kind: FileLedgerOpKind.deleted,
                isDirectory: true,
              ),
            );
            changed = true;
            continue;
          }
          if (st.size > _maxFileBytes) {
            skipped.add(st.displayPath);
            entries.add(
              FileLedgerEntry(
                path: st.key,
                displayPath: st.displayPath,
                kind: FileLedgerOpKind.deleted,
                skippedOversize: true,
              ),
            );
            changed = true;
            continue;
          }
          final bytes = await target.readBytes(st.key);
          final hash = bytes == null
              ? null
              : await blobs.putBytes(bytes, maxBytes: _maxFileBytes);
          if (bytes != null && hash == null) {
            skipped.add(st.displayPath);
          }
          entries.add(
            FileLedgerEntry(
              path: st.key,
              displayPath: st.displayPath,
              kind: FileLedgerOpKind.deleted,
              oldHash: hash,
              skippedOversize: bytes != null && hash == null,
            ),
          );
          changed = true;
          continue;
        }

        if (toolName == 'create_directory') {
          if (st.exists) continue;
          entries.add(
            FileLedgerEntry(
              path: st.key,
              displayPath: st.displayPath,
              kind: FileLedgerOpKind.created,
              isDirectory: true,
            ),
          );
          changed = true;
          continue;
        }

        // write / edit / pptx_* 等内容写入工具
        if (!st.exists) {
          entries.add(
            FileLedgerEntry(
              path: st.key,
              displayPath: st.displayPath,
              kind: FileLedgerOpKind.created,
            ),
          );
          changed = true;
          continue;
        }
        if (st.isDirectory) continue;
        if (st.size > _maxFileBytes) {
          skipped.add(st.displayPath);
          entries.add(
            FileLedgerEntry(
              path: st.key,
              displayPath: st.displayPath,
              kind: FileLedgerOpKind.modified,
              skippedOversize: true,
            ),
          );
          changed = true;
          continue;
        }
        final bytes = await target.readBytes(st.key);
        final hash = bytes == null
            ? null
            : await blobs.putBytes(bytes, maxBytes: _maxFileBytes);
        if (bytes != null && hash == null) {
          skipped.add(st.displayPath);
        }
        entries.add(
          FileLedgerEntry(
            path: st.key,
            displayPath: st.displayPath,
            kind: FileLedgerOpKind.modified,
            oldHash: hash,
            skippedOversize: bytes != null && hash == null,
          ),
        );
        changed = true;
      }
    }

    if (!changed && existingLedgerId != null && existingLedgerId.isNotEmpty) {
      return const AgentCheckpointResult.ok({});
    }

    await _writeLedger(baseDir, blobs, safeTask, ledgerId, entries);
    return AgentCheckpointResult.ok(
      {kFileLedgerRepoKey: ledgerId},
      skippedFiles: skipped.isEmpty ? const {} : {kFileLedgerRepoKey: skipped},
    );
  }

  Future<List<FileLedgerEntry>> _loadMergedEntries(
    Directory baseDir,
    String rawLedgerIds,
  ) async {
    final ids = parseLedgerIds(rawLedgerIds);
    if (ids.isEmpty) {
      throw StateError('检查点没有可用的账本记录，无法回滚');
    }
    final ordered = <List<FileLedgerEntry>>[];
    for (final id in ids) {
      final ledger = await _readLedgerById(baseDir, id);
      if (ledger == null) {
        throw StateError('检查点提交已不存在（可能被清理），无法回滚');
      }
      ordered.add(ledger);
    }
    return mergeLedgerEntries(ordered);
  }

  @override
  Future<CheckpointPreviewResult> previewRollback({
    required String? workspaceId,
    required Map<String, String> commits,
    Map<String, List<String>> skippedFiles = const {},
    Future<void>? cancelSignal,
  }) async {
    final rawIds = commits[kFileLedgerRepoKey];
    if (rawIds == null || rawIds.isEmpty) {
      return const CheckpointPreviewResult(files: []);
    }
    final resolved = await _resolveTarget(workspaceId);
    if (resolved.unavailableReason != null || resolved.target == null) {
      throw StateError(resolved.unavailableReason ?? '工作区不可用');
    }
    final target = resolved.target!;
    final baseDir = await _resolveStoreDir(target.workspaceId);
    final blobs = ContentAddressedBlobStore(baseDir: baseDir);
    final entries = await _loadMergedEntries(baseDir, rawIds);

    final files = <RollbackFileChange>[];
    for (final entry in entries) {
      if (entry.skippedOversize) continue;
      final st = await target.stat(entry.path);
      switch (entry.kind) {
        case FileLedgerOpKind.created:
          if (!st.exists) continue;
          final curBytes = st.isDirectory
              ? null
              : await target.readBytes(st.key);
          final (ins, del) = _lineDiffCounts(null, curBytes);
          files.add(
            RollbackFileChange(
              path: entry.displayPath,
              kind: RollbackFileKind.added,
              repoRoot: kFileLedgerRepoKey,
              repoName: kLedgerRepoDisplayName,
              insertions: ins,
              deletions: del,
            ),
          );
        case FileLedgerOpKind.modified:
          final oldBytes = entry.oldHash == null
              ? null
              : await blobs.readBytes(entry.oldHash!);
          if (!st.exists) {
            final (ins, del) = _lineDiffCounts(oldBytes, null);
            files.add(
              RollbackFileChange(
                path: entry.displayPath,
                kind: RollbackFileKind.deleted,
                repoRoot: kFileLedgerRepoKey,
                repoName: kLedgerRepoDisplayName,
                insertions: ins,
                deletions: del,
              ),
            );
            continue;
          }
          final curBytes = await target.readBytes(st.key);
          if (curBytes == null) continue;
          final curHash = sha256.convert(curBytes).toString();
          if (curHash == entry.oldHash) continue;
          final (ins, del) = _lineDiffCounts(oldBytes, curBytes);
          files.add(
            RollbackFileChange(
              path: entry.displayPath,
              kind: RollbackFileKind.modified,
              repoRoot: kFileLedgerRepoKey,
              repoName: kLedgerRepoDisplayName,
              insertions: ins,
              deletions: del,
            ),
          );
        case FileLedgerOpKind.deleted:
          final oldBytes = entry.oldHash == null
              ? null
              : await blobs.readBytes(entry.oldHash!);
          if (!st.exists) {
            final (ins, del) = _lineDiffCounts(oldBytes, null);
            files.add(
              RollbackFileChange(
                path: entry.displayPath,
                kind: RollbackFileKind.deleted,
                repoRoot: kFileLedgerRepoKey,
                repoName: kLedgerRepoDisplayName,
                insertions: ins,
                deletions: del,
              ),
            );
            continue;
          }
          if (st.isDirectory) continue;
          final curBytes = await target.readBytes(st.key);
          if (curBytes != null &&
              sha256.convert(curBytes).toString() == entry.oldHash) {
            continue;
          }
          final (ins, del) = _lineDiffCounts(oldBytes, curBytes);
          files.add(
            RollbackFileChange(
              path: entry.displayPath,
              kind: RollbackFileKind.modified,
              repoRoot: kFileLedgerRepoKey,
              repoName: kLedgerRepoDisplayName,
              insertions: ins,
              deletions: del,
            ),
          );
        case FileLedgerOpKind.moved:
          final srcExists =
              entry.fromPath != null &&
              (await target.stat(entry.fromPath!)).exists;
          if (!st.exists && srcExists) continue;
          files.add(
            RollbackFileChange(
              path: entry.displayPath,
              kind: RollbackFileKind.modified,
              repoRoot: kFileLedgerRepoKey,
              repoName: kLedgerRepoDisplayName,
            ),
          );
      }
    }
    files.sort((a, b) => a.path.compareTo(b.path));
    return CheckpointPreviewResult(files: files);
  }

  @override
  Future<String> loadFileDiff({
    required String? workspaceId,
    required Map<String, String> commits,
    required RollbackFileChange file,
    Future<void>? cancelSignal,
  }) async {
    final rawIds = commits[kFileLedgerRepoKey];
    if (rawIds == null || rawIds.isEmpty) return '';
    final resolved = await _resolveTarget(workspaceId);
    if (resolved.unavailableReason != null || resolved.target == null) {
      throw StateError(resolved.unavailableReason ?? '工作区不可用');
    }
    final target = resolved.target!;
    final baseDir = await _resolveStoreDir(target.workspaceId);
    final blobs = ContentAddressedBlobStore(baseDir: baseDir);
    final entries = await _loadMergedEntries(baseDir, rawIds);
    final entry = entries
        .where((e) => e.displayPath == file.path || e.path == file.path)
        .firstOrNull;
    if (entry == null) return '';

    if (entry.kind == FileLedgerOpKind.moved) {
      final from = entry.fromDisplayPath ?? entry.fromPath ?? '';
      return '（文件移动：${from.isEmpty ? '原路径' : from} → ${entry.displayPath}；回滚将移回原路径）';
    }
    if (entry.isDirectory) {
      return '（目录操作：${entry.displayPath}）';
    }

    final oldBytes = entry.oldHash == null
        ? null
        : await blobs.readBytes(entry.oldHash!);
    final st = await target.stat(entry.path);
    final curBytes = st.exists && !st.isDirectory
        ? await target.readBytes(st.key)
        : null;
    return formatTextDiff(
      path: entry.displayPath,
      beforeBytes: oldBytes,
      afterBytes: curBytes,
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
    final rawIds = commits[kFileLedgerRepoKey];
    if (rawIds == null || rawIds.isEmpty) {
      return const AgentRollbackResult(safetyCommits: {}, files: []);
    }
    final resolved = await _resolveTarget(workspaceId);
    if (resolved.unavailableReason != null || resolved.target == null) {
      throw StateError(resolved.unavailableReason ?? '工作区不可用');
    }
    final target = resolved.target!;
    final baseDir = await _resolveStoreDir(target.workspaceId);
    final blobs = ContentAddressedBlobStore(baseDir: baseDir);
    final allEntries = await _loadMergedEntries(baseDir, rawIds);

    final selectedSet = selectedFilesByRepo?[kFileLedgerRepoKey]?.toSet();
    final activeEntries = [
      for (final e in allEntries)
        if (!e.skippedOversize &&
            (selectedSet == null ||
                selectedSet.contains(e.displayPath) ||
                selectedSet.contains(e.path)))
          e,
    ];
    if (activeEntries.isEmpty) {
      return const AgentRollbackResult(safetyCommits: {}, files: []);
    }

    // 第 1 阶段：为即将还原的条目落对称安全账本，支持用户一键撤回回滚。
    final safeTask = safeTaskKey(taskId);
    final safetyLedgerId = _nextLedgerId();
    final safetyEntries = <FileLedgerEntry>[];
    for (final entry in activeEntries) {
      final st = await target.stat(entry.path);
      switch (entry.kind) {
        case FileLedgerOpKind.created:
          if (!st.exists) continue;
          if (st.isDirectory) {
            safetyEntries.add(
              FileLedgerEntry(
                path: st.key,
                displayPath: entry.displayPath,
                kind: FileLedgerOpKind.deleted,
                isDirectory: true,
              ),
            );
          } else {
            final cur = await target.readBytes(st.key);
            final h = cur == null
                ? null
                : await blobs.putBytes(cur, maxBytes: _maxFileBytes);
            safetyEntries.add(
              FileLedgerEntry(
                path: st.key,
                displayPath: entry.displayPath,
                kind: FileLedgerOpKind.deleted,
                oldHash: h,
              ),
            );
          }
        case FileLedgerOpKind.modified || FileLedgerOpKind.deleted:
          if (!st.exists) {
            safetyEntries.add(
              FileLedgerEntry(
                path: entry.path,
                displayPath: entry.displayPath,
                kind: FileLedgerOpKind.created,
                isDirectory: entry.isDirectory,
              ),
            );
          } else if (!st.isDirectory) {
            final cur = await target.readBytes(st.key);
            final h = cur == null
                ? null
                : await blobs.putBytes(cur, maxBytes: _maxFileBytes);
            safetyEntries.add(
              FileLedgerEntry(
                path: st.key,
                displayPath: entry.displayPath,
                kind: FileLedgerOpKind.modified,
                oldHash: h,
              ),
            );
          }
        case FileLedgerOpKind.moved:
          if (entry.fromPath != null) {
            final curDst = st.exists && !st.isDirectory
                ? await target.readBytes(st.key)
                : null;
            final curDstHash = curDst == null
                ? null
                : await blobs.putBytes(curDst, maxBytes: _maxFileBytes);
            safetyEntries.add(
              FileLedgerEntry(
                path: entry.fromPath!,
                displayPath: entry.fromDisplayPath ?? entry.fromPath!,
                kind: FileLedgerOpKind.moved,
                fromPath: entry.path,
                fromDisplayPath: entry.displayPath,
                sourceBackupHash: curDstHash,
              ),
            );
          }
      }
    }
    await _writeLedger(baseDir, blobs, safeTask, safetyLedgerId, safetyEntries);
    final safetyCommits = {kFileLedgerRepoKey: safetyLedgerId};

    // 第 2 阶段：逐条执行工作区还原；部分失败时携带 safetyCommits 抛出部分失败异常。
    final touched = <RollbackFileChange>[];
    final errors = <String>[];

    for (final entry in activeEntries) {
      try {
        switch (entry.kind) {
          case FileLedgerOpKind.created:
            final st = await target.stat(entry.path);
            if (!st.exists) continue;
            await target.deleteEntry(st.key, isDirectory: entry.isDirectory);
            touched.add(
              RollbackFileChange(
                path: entry.displayPath,
                kind: RollbackFileKind.added,
                repoRoot: kFileLedgerRepoKey,
                repoName: kLedgerRepoDisplayName,
              ),
            );
          case FileLedgerOpKind.modified:
            if (entry.oldHash == null) continue;
            final oldBytes = await blobs.readBytes(entry.oldHash!);
            if (oldBytes == null) {
              errors.add('${entry.displayPath}：备份对象缺失');
              continue;
            }
            final st = await target.stat(entry.path);
            if (st.exists && !st.isDirectory) {
              final cur = await target.readBytes(st.key);
              if (cur != null &&
                  sha256.convert(cur).toString() == entry.oldHash) {
                continue;
              }
            }
            await target.writeBytes(entry.path, oldBytes);
            touched.add(
              RollbackFileChange(
                path: entry.displayPath,
                kind: st.exists
                    ? RollbackFileKind.modified
                    : RollbackFileKind.deleted,
                repoRoot: kFileLedgerRepoKey,
                repoName: kLedgerRepoDisplayName,
              ),
            );
          case FileLedgerOpKind.deleted:
            if (entry.isDirectory) {
              await target.createDir(entry.path);
            } else {
              if (entry.oldHash == null) continue;
              final oldBytes = await blobs.readBytes(entry.oldHash!);
              if (oldBytes == null) {
                errors.add('${entry.displayPath}：备份对象缺失');
                continue;
              }
              await target.writeBytes(entry.path, oldBytes);
            }
            touched.add(
              RollbackFileChange(
                path: entry.displayPath,
                kind: RollbackFileKind.deleted,
                repoRoot: kFileLedgerRepoKey,
                repoName: kLedgerRepoDisplayName,
              ),
            );
          case FileLedgerOpKind.moved:
            final fromPath = entry.fromPath;
            if (fromPath == null) continue;
            final dstStat = await target.stat(entry.path);
            if (dstStat.exists) {
              await target.moveEntry(dstStat.key, fromPath);
            } else if (entry.sourceBackupHash != null) {
              final backup = await blobs.readBytes(entry.sourceBackupHash!);
              if (backup != null) {
                await target.writeBytes(fromPath, backup);
              }
            }
            if (entry.oldHash != null) {
              final oldTarget = await blobs.readBytes(entry.oldHash!);
              if (oldTarget != null) {
                await target.writeBytes(entry.path, oldTarget);
              }
            }
            touched.add(
              RollbackFileChange(
                path: entry.displayPath,
                kind: RollbackFileKind.modified,
                repoRoot: kFileLedgerRepoKey,
                repoName: kLedgerRepoDisplayName,
              ),
            );
        }
      } catch (e) {
        errors.add('${entry.displayPath}：$e');
      }
    }

    if (errors.isNotEmpty) {
      throw CheckpointRollbackPartialFailure(
        message: '文件账本还原部分失败：${errors.join('；')}',
        safetyCommits: safetyCommits,
      );
    }

    return AgentRollbackResult(safetyCommits: safetyCommits, files: touched);
  }

  @override
  Future<void> pruneUnreferencedRefs({
    required String taskId,
    required String? workspaceId,
    required Map<String, Set<String>> keepCommitsByRepo,
    Future<void>? cancelSignal,
  }) async {
    if (workspaceId == null || workspaceId.isEmpty) return;
    final keepRaw = keepCommitsByRepo[kFileLedgerRepoKey];
    if (keepRaw == null) return;
    try {
      final baseDir = await _resolveStoreDir(workspaceId);
      final blobs = ContentAddressedBlobStore(baseDir: baseDir);
      final safeTask = safeTaskKey(taskId);
      final keepIds = <String>{
        for (final raw in keepRaw) ...parseLedgerIds(raw),
      };
      final dir = _taskLedgerDir(baseDir, safeTask);
      if (await dir.exists()) {
        await for (final entity in dir.list()) {
          if (entity is! File) continue;
          final name = p.basenameWithoutExtension(entity.path);
          if (!keepIds.contains(name)) {
            try {
              await entity.delete();
            } catch (_) {}
          }
        }
      }
      final keepOwners = {for (final id in keepIds) pinOwnerFor(safeTask, id)};
      await blobs.retainOnlyOwners(pinPrefixForTask(safeTask), keepOwners);
      final historyLive = await _readHistoryLiveHashes(baseDir);
      await blobs.sweepOrphans(historyLive);
    } catch (_) {}
  }

  @override
  Future<void> cleanupTasks({
    required String? workspaceId,
    required List<String> taskIds,
    Iterable<String> knownRepoRoots = const [],
    Future<void>? cancelSignal,
  }) async {
    if (workspaceId == null || workspaceId.isEmpty || taskIds.isEmpty) return;
    try {
      final baseDir = await _resolveStoreDir(workspaceId);
      final blobs = ContentAddressedBlobStore(baseDir: baseDir);
      for (final taskId in taskIds) {
        if (taskId.isEmpty) continue;
        final safeTask = safeTaskKey(taskId);
        final dir = _taskLedgerDir(baseDir, safeTask);
        if (await dir.exists()) {
          try {
            await dir.delete(recursive: true);
          } catch (_) {}
        }
        await blobs.unpinByPrefix(pinPrefixForTask(safeTask));
      }
      final historyLive = await _readHistoryLiveHashes(baseDir);
      await blobs.sweepOrphans(historyLive);
    } catch (_) {}
  }

  /// 统计单个工作区下本地文件账本与对象库占用（供设置页存储治理使用）。
  Future<({int ledgerCount, int objectCount, int totalBytes})> measureStorage(
    String workspaceId,
  ) async {
    try {
      final baseDir = await _resolveStoreDir(workspaceId);
      final blobs = ContentAddressedBlobStore(baseDir: baseDir);
      var ledgerCount = 0;
      var ledgerJsonBytes = 0;
      final root = _ledgersRoot(baseDir);
      if (await root.exists()) {
        await for (final entity in root.list(recursive: true)) {
          if (entity is File && entity.path.endsWith('.json')) {
            ledgerCount++;
            try {
              ledgerJsonBytes += await entity.length();
            } catch (_) {}
          }
        }
      }
      final usage = await blobs.measureUsage();
      return (
        ledgerCount: ledgerCount,
        objectCount: usage.objectCount,
        totalBytes: usage.totalBytes + ledgerJsonBytes,
      );
    } catch (_) {
      return (ledgerCount: 0, objectCount: 0, totalBytes: 0);
    }
  }

  /// 一键清理指定工作区下全部智能体写前账本与 pin（仍保留编辑器文件历史对象）。
  Future<void> clearAllLedgers(String workspaceId) async {
    try {
      final baseDir = await _resolveStoreDir(workspaceId);
      final blobs = ContentAddressedBlobStore(baseDir: baseDir);
      final root = _ledgersRoot(baseDir);
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
      await blobs.unpinByPrefix(_pinPrefixAll());
      final historyLive = await _readHistoryLiveHashes(baseDir);
      await blobs.sweepOrphans(historyLive);
    } catch (_) {}
  }

  @override
  void invalidateCache([String? workspaceId]) {}
}
