import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// 默认允许落盘的单对象最大字节数（10MB，与检查点大文件上限对齐）。
const int kContentBlobDefaultMaxBytes = 10 * 1024 * 1024;

/// 共享内容寻址二进制对象存储（sha256 去重 + owner 级 pin 保护）：
///
/// 供工作区文件历史（`WorkspaceFileHistoryStore`）与智能体写前账本
/// （`FileLedgerCheckpointBackend`）共用同一份 `<baseDir>/objects/`：
/// - 支持原始 `Uint8List` 字节（覆盖 `.pptx`、图片等二进制文件）；
/// - 通过 `<baseDir>/pins.json` 记录活跃检查点 pin 住的 hash，
///   确保文件历史按单文件 30 份滚动裁剪时绝不误删检查点引用的对象；
/// - 同一物理目录路径共享串行队列，避免多实例并发读写 `pins.json` 或清理竞态。
class ContentAddressedBlobStore {
  ContentAddressedBlobStore({required this.baseDir});

  final Directory baseDir;

  static final Map<String, Future<void>> _dirLocks = {};

  Directory get objectsDir => Directory(p.join(baseDir.path, 'objects'));
  File get _pinsFile => File(p.join(baseDir.path, 'pins.json'));

  String get _lockKey => p.normalize(baseDir.path);

  Future<T> _locked<T>(Future<T> Function() op) {
    final key = _lockKey;
    final prev = _dirLocks[key] ?? Future<void>.value();
    final run = prev.then((_) => op());
    _dirLocks[key] = run.then<void>((_) {}, onError: (_) {});
    return run;
  }

  Future<Map<String, Set<String>>> _readPinsUnlocked() async {
    try {
      if (!await _pinsFile.exists()) return {};
      final decoded = jsonDecode(await _pinsFile.readAsString());
      if (decoded is! Map<String, dynamic>) return {};
      final map = <String, Set<String>>{};
      for (final MapEntry(:key, :value) in decoded.entries) {
        if (value is List) {
          final hashes = {
            for (final item in value)
              if (item is String && item.isNotEmpty) item,
          };
          if (hashes.isNotEmpty) map[key] = hashes;
        }
      }
      return map;
    } catch (_) {
      return {};
    }
  }

  Future<void> _writePinsUnlocked(Map<String, Set<String>> pins) async {
    await baseDir.create(recursive: true);
    if (pins.isEmpty) {
      if (await _pinsFile.exists()) {
        await _pinsFile.delete();
      }
      return;
    }
    final encoded = jsonEncode({
      for (final MapEntry(:key, :value) in pins.entries)
        if (value.isNotEmpty) key: value.toList(),
    });
    await _pinsFile.writeAsString(encoded);
  }

  /// 写入原始字节并返回 sha256；超过 [maxBytes] 返回 null。
  Future<String?> putBytes(
    Uint8List bytes, {
    int maxBytes = kContentBlobDefaultMaxBytes,
  }) async {
    if (bytes.length > maxBytes) return null;
    final hash = sha256.convert(bytes).toString();
    await _locked(() async {
      await objectsDir.create(recursive: true);
      final file = File(p.join(objectsDir.path, hash));
      if (!await file.exists()) {
        await file.writeAsBytes(bytes, flush: true);
      }
    });
    return hash;
  }

  /// 读取对象原始字节；缺失时返回 null。
  Future<Uint8List?> readBytes(String hash) async {
    if (hash.isEmpty) return null;
    try {
      final file = File(p.join(objectsDir.path, hash));
      if (!await file.exists()) return null;
      return await file.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  /// 读取 UTF-8 文本对象；缺失或非文本时返回 null。
  Future<String?> readUtf8(String hash) async {
    final bytes = await readBytes(hash);
    if (bytes == null) return null;
    try {
      return utf8.decode(bytes);
    } catch (_) {
      return null;
    }
  }

  /// 为 [ownerKey] 登记/追加被 pin 住的 hash 集合。
  Future<void> pin(String ownerKey, Iterable<String> hashes) {
    final clean = {
      for (final h in hashes)
        if (h.isNotEmpty) h,
    };
    if (clean.isEmpty) return Future.value();
    return _locked(() async {
      final pins = await _readPinsUnlocked();
      (pins[ownerKey] ??= <String>{}).addAll(clean);
      await _writePinsUnlocked(pins);
    });
  }

  /// 解除单个 [ownerKey] 的 pin。
  Future<void> unpin(String ownerKey) {
    return _locked(() async {
      final pins = await _readPinsUnlocked();
      if (pins.remove(ownerKey) != null) {
        await _writePinsUnlocked(pins);
      }
    });
  }

  /// 解除所有以 [prefix] 开头的 owner pin（如清理整个任务或全部检查点）。
  Future<void> unpinByPrefix(String prefix) {
    return _locked(() async {
      final pins = await _readPinsUnlocked();
      final before = pins.length;
      pins.removeWhere((k, _) => k.startsWith(prefix));
      if (pins.length != before) {
        await _writePinsUnlocked(pins);
      }
    });
  }

  /// 仅保留 [prefix] 命名空间中属于 [keepOwners] 的 pin，其余移除（截断清理用）。
  Future<void> retainOnlyOwners(String prefix, Set<String> keepOwners) {
    return _locked(() async {
      final pins = await _readPinsUnlocked();
      final before = pins.length;
      pins.removeWhere(
        (k, _) => k.startsWith(prefix) && !keepOwners.contains(k),
      );
      if (pins.length != before) {
        await _writePinsUnlocked(pins);
      }
    });
  }

  /// 返回当前全部活跃 owner pin 住的 hash 并集。
  Future<Set<String>> allPinnedHashes() {
    return _locked(() async {
      final pins = await _readPinsUnlocked();
      return {for (final set in pins.values) ...set};
    });
  }

  /// 回收孤儿对象：仅删除既不在 [externalLiveHashes] 也不在任何 pin 集合里的文件。
  Future<void> sweepOrphans(Set<String> externalLiveHashes) {
    return _locked(() async {
      if (!await objectsDir.exists()) return;
      final pins = await _readPinsUnlocked();
      final live = <String>{
        ...externalLiveHashes,
        for (final set in pins.values) ...set,
      };
      try {
        await for (final entity in objectsDir.list()) {
          if (entity is! File) continue;
          final name = p.basename(entity.path);
          if (!live.contains(name)) {
            try {
              await entity.delete();
            } catch (_) {}
          }
        }
      } catch (_) {}
    });
  }

  /// 统计对象库当前文件数与总字节数。
  Future<({int objectCount, int totalBytes})> measureUsage() async {
    if (!await objectsDir.exists()) {
      return (objectCount: 0, totalBytes: 0);
    }
    var count = 0;
    var bytes = 0;
    try {
      await for (final entity in objectsDir.list()) {
        if (entity is! File) continue;
        count++;
        try {
          bytes += await entity.length();
        } catch (_) {}
      }
    } catch (_) {}
    return (objectCount: count, totalBytes: bytes);
  }
}
