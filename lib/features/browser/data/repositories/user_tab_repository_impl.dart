import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'package:aetherlink_flutter/features/browser/domain/entities/user_tab_snapshot.dart';
import 'package:aetherlink_flutter/features/browser/domain/repositories/user_tab_repository.dart';

/// `<应用支持目录>/browser/user_tabs.json`（version 1）。
///
/// 文件格式与重构前的 `_UserTabStore` 完全一致，升级后已保存的标签照常恢复。
class UserTabRepositoryImpl implements UserTabRepository {
  UserTabRepositoryImpl({Future<Directory> Function()? rootDir})
    : _rootDir = rootDir ?? getApplicationSupportDirectory;

  final Future<Directory> Function() _rootDir;
  Future<void> _writes = Future<void>.value();

  Future<File> _file() async {
    final dir = Directory('${(await _rootDir()).path}/browser');
    await dir.create(recursive: true);
    return File('${dir.path}/user_tabs.json');
  }

  @override
  Future<UserTabSnapshot> load() async {
    try {
      final file = await _file();
      if (!await file.exists()) return UserTabSnapshot.empty;
      final data = jsonDecode(await file.readAsString());
      if (data is! Map || data['version'] != 1) return UserTabSnapshot.empty;
      return UserTabSnapshot(
        tabs: [
          for (final t in (data['tabs'] as List? ?? const []))
            if (t is Map && t['id'] is String && t['url'] is String)
              SavedUserTab(id: t['id'] as String, url: t['url'] as String),
        ],
        selectedId: data['selected'] as String?,
      );
    } catch (_) {
      return UserTabSnapshot.empty;
    }
  }

  /// 串行写，先写临时文件再替换，避免半截文件。
  @override
  Future<void> save(UserTabSnapshot snapshot) {
    final encoded = jsonEncode({
      'version': 1,
      'selected': snapshot.selectedId,
      'tabs': [
        for (final tab in snapshot.tabs) {'id': tab.id, 'url': tab.url},
      ],
    });
    return _writes = _writes.then((_) async {
      try {
        final file = await _file();
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(encoded, flush: true);
        await tmp.rename(file.path);
      } catch (_) {}
    });
  }
}
