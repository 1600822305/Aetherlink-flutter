import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_models.dart';

/// 小型 JSON 文件读写：写入先落临时文件再 rename，避免半截文件。
class _JsonFile {
  _JsonFile(this._resolveFile);

  final Future<File> Function() _resolveFile;

  Future<Object?> read() async {
    try {
      final file = await _resolveFile();
      if (!await file.exists()) return null;
      return jsonDecode(await file.readAsString());
    } catch (_) {
      return null;
    }
  }

  Future<void> write(Object json) async {
    final file = await _resolveFile();
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode(json), flush: true);
    await tmp.rename(file.path);
  }
}

/// 记录每个工作区里「建过检查点」的 Git 仓库，统计时直接查这些仓库，
/// 不必每次在工作区里 `find`。
///
/// 语义：某工作区有记录（哪怕是空集）= 已完成过一次完整发现，记录可信；
/// 没有记录 = 未知，需要发现一次。新建检查点只向已有记录追加，不会凭一次
/// 快照就建立记录——否则升级前在别的仓库建的旧检查点会被漏算。
class CheckpointRepoRegistry {
  CheckpointRepoRegistry({required Future<File> Function() resolveFile})
    : _file = _JsonFile(resolveFile);

  final _JsonFile _file;
  Map<String, Set<String>>? _data;
  Future<void> _queue = Future.value();

  Future<Map<String, Set<String>>> _load() async {
    final cached = _data;
    if (cached != null) return cached;
    final map = <String, Set<String>>{};
    final raw = await _file.read();
    if (raw is Map) {
      for (final MapEntry(:key, :value) in raw.entries) {
        if (key is String && value is List) {
          map[key] = {
            for (final v in value)
              if (v is String) v,
          };
        }
      }
    }
    return _data ??= map;
  }

  Future<void> _mutate(bool Function(Map<String, Set<String>> data) change) {
    return _queue = _queue.then((_) async {
      try {
        final data = await _load();
        if (change(data)) {
          await _file.write({
            for (final e in data.entries) e.key: e.value.toList(),
          });
        }
      } catch (_) {}
    });
  }

  /// 已完整发现过的工作区返回其检查点仓库（可为空集）；未知时返回 null。
  Future<Set<String>?> rootsFor(String workspaceId) async {
    await _queue;
    return (await _load())[workspaceId]?.toSet();
  }

  /// 完整发现后写入（与已有记录取并集）。
  Future<void> recordDiscovered(String workspaceId, Iterable<String> roots) =>
      _mutate((data) {
        final set = data[workspaceId] ??= <String>{};
        final before = set.length;
        set.addAll(roots.where((r) => r.isNotEmpty));
        return set.length != before || before == 0;
      });

  /// 新建检查点时追加仓库；工作区尚未完整发现过则忽略。
  Future<void> addIfTracked(String workspaceId, Iterable<String> roots) =>
      _mutate((data) {
        final set = data[workspaceId];
        if (set == null) return false;
        final before = set.length;
        set.addAll(roots.where((r) => r.isNotEmpty));
        return set.length != before;
      });
}

/// 上一次检查点占用统计结果的本地缓存。
class CheckpointStorageCacheStore {
  CheckpointStorageCacheStore({required Future<File> Function() resolveFile})
    : _file = _JsonFile(resolveFile);

  final _JsonFile _file;

  Future<CheckpointStorageSnapshot?> read() async {
    final raw = await _file.read();
    if (raw is! Map) return null;
    final at = DateTime.tryParse('${raw['measuredAt']}');
    final list = raw['summaries'];
    if (at == null || list is! List) return null;
    return CheckpointStorageSnapshot(
      measuredAt: at,
      summaries: [
        for (final item in list)
          if (item is Map && item['workspaceId'] is String) _decode(item),
      ],
    );
  }

  Future<void> write(CheckpointStorageSnapshot snapshot) async {
    try {
      await _file.write({
        'measuredAt': snapshot.measuredAt.toIso8601String(),
        'summaries': [for (final s in snapshot.summaries) _encode(s)],
      });
    } catch (_) {}
  }

  static Map<String, Object?> _encode(CheckpointStorageSummary s) => {
    'workspaceId': s.workspaceId,
    'workspaceName': s.workspaceName,
    'canExec': s.canExec,
    'gitRepoCount': s.gitRepoCount,
    'gitRefCount': s.gitRefCount,
    'gitIndexBytes': s.gitIndexBytes,
    'ledgerCount': s.ledgerCount,
    'ledgerObjectCount': s.ledgerObjectCount,
    'ledgerBytes': s.ledgerBytes,
  };

  static CheckpointStorageSummary _decode(Map<dynamic, dynamic> m) {
    int n(String k) => m[k] is int ? m[k] as int : 0;
    return CheckpointStorageSummary(
      workspaceId: m['workspaceId'] as String,
      workspaceName: m['workspaceName'] is String
          ? m['workspaceName'] as String
          : '',
      canExec: m['canExec'] == true,
      gitRepoCount: n('gitRepoCount'),
      gitRefCount: n('gitRefCount'),
      gitIndexBytes: n('gitIndexBytes'),
      ledgerCount: n('ledgerCount'),
      ledgerObjectCount: n('ledgerObjectCount'),
      ledgerBytes: n('ledgerBytes'),
    );
  }
}
