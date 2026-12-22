part of '../file_editor_write_handlers.dart';

Future<McpToolResult> moveEntry(Ref ref, Map<String, Object?> args) async {
  final raw =
      optionalString(args, 'path') ?? requireString(args, 'source_path');
  final destination = optionalString(args, 'destination_path');
  final name = optionalString(args, 'new_name');
  if (destination == null && name == null) {
    throw const FileEditorError('请提供 destination_path 或 new_name。');
  }
  final src = await resolvePathArg(ref, args, raw);
  final backend = src.backend;
  final source = await backend.getFileInfo(src.path);
  final String parent;
  if (destination != null) {
    final target = await resolvePathArg(ref, args, destination);
    if (!identical(target.backend, backend)) {
      throw const FileEditorError('不能跨文件后端移动，请先复制并验证目标。');
    }
    parent = target.path;
  } else if (!src.path.contains('://')) {
    parent = p.posix.dirname(p.posix.normalize(src.path));
  } else {
    if (raw.contains('://')) {
      throw const FileEditorError(
        '无法从文件句柄确定父目录。请用工作区相对路径改名，或传 destination_path。',
      );
    }
    parent = (await resolvePathArg(ref, args, p.posix.dirname(raw))).path;
  }
  final store = ref.read(fileReadStateProvider);
  final result = await moveWorkspaceEntry(
    backend,
    source,
    parent,
    newName: name,
    renameOnly: destination == null,
    overwrite: optionalBool(args, 'overwrite'),
    invalidate: (path) => store.invalidate(store.keyFor(backend, path)),
  );
  return fileEditorOk(result);
}

String _normalizedEntry(String path) =>
    path.contains('://') ? path : p.posix.normalize(path);

Future<Map<String, Object?>> moveWorkspaceEntry(
  WorkspaceBackend backend,
  WorkspaceEntry source,
  String parent, {
  String? newName,
  bool renameOnly = false,
  bool overwrite = false,
  void Function(String path)? invalidate,
}) async {
  final name = _entryName(newName ?? source.name);
  final path = source.path;
  final from = _normalizedEntry(path);
  final to = _normalizedEntry(parent);
  if (backend.isProtectedPath(path)) throw const FileEditorError('不能移动受保护的路径。');
  if (source.isDirectory && !renameOnly) {
    if (path.contains('://')) {
      await _rejectDescendant(backend, path, parent);
    } else if (from == to || p.posix.isWithin(from, to)) {
      throw const FileEditorError('不能把目录移动到自身或其子目录。');
    }
  }
  final entries = await backend.listDir(parent);
  final clash = entries.where((e) => e.name == name).firstOrNull;
  final sameParent = entries.any((e) => _normalizedEntry(e.path) == from);
  if (renameOnly && !sameParent) {
    throw const FileEditorError('无法验证源文件所属目录，未改名。');
  }
  if ((sameParent && name == source.name) ||
      (clash != null && _normalizedEntry(clash.path) == from)) {
    throw const FileEditorError('源与目标相同，未做任何修改。');
  }
  if (clash != null) {
    if (!overwrite) {
      throw FileEditorError('目标「$name」已存在。如需覆盖请传 overwrite=true。');
    }
    if (clash.isDirectory != source.isDirectory ||
        backend.isProtectedPath(clash.path)) {
      throw const FileEditorError('目标类型不同或受保护，无法覆盖。');
    }
    if (clash.isDirectory) {
      if (path.contains('://')) {
        await _rejectDescendant(backend, clash.path, path);
      } else if (p.posix.isWithin(_normalizedEntry(clash.path), from)) {
        throw const FileEditorError('不能覆盖源路径的父目录。');
      }
    }
  }

  invalidate?.call(path);
  String? backup;
  if (clash != null) {
    invalidate?.call(clash.path);
    // 先在目标目录保留旧目标。移动失败时绝不删除可能已写入的新文件。
    final temp =
        '.aetherlink-backup-${DateTime.now().microsecondsSinceEpoch}-${Random().nextInt(1 << 30)}';
    if (entries.any((e) => e.name == temp)) {
      throw const FileEditorError('临时名称冲突，请重试。');
    }
    backup = await backend.rename(clash.path, temp);
  }
  final String moved;
  try {
    if (renameOnly || sameParent) {
      moved = await backend.rename(path, name);
    } else if (name == source.name) {
      moved = await backend.move(path, parent);
    } else {
      moved = await backend.copy(path, parent, newName: name);
      if ((await backend.getFileInfo(moved)).name != name || moved == path) {
        throw FileEditorError('复制后的目标路径异常，保留原文件。请检查 $moved');
      }
      try {
        await backend.delete(
          path,
          isDirectory: source.isDirectory,
          recursive: source.isDirectory,
        );
      } catch (e) {
        throw FileEditorError('目标已复制到 $moved，清理原路径 $path 失败：$e');
      }
    }
    if (backup != null &&
        (moved == backup || (await backend.getFileInfo(moved)).name != name)) {
      throw FileEditorError('移动后无法确认目标，请检查 $moved');
    }
  } catch (e) {
    if (backup == null) rethrow;
    try {
      if (await findChildByName(backend, parent, name) != null) {
        throw const FileEditorError('目标已被占用');
      }
      await backend.rename(backup, name);
    } catch (restore) {
      throw FileEditorError(
        '移动失败：$e。无法自动恢复（$restore），请检查备份 $backup 和原路径 $path。',
      );
    }
    throw FileEditorError('移动失败，旧目标已恢复：$e');
  }
  invalidate?.call(moved);
  String? warning;
  if (backup != null) {
    try {
      await backend.delete(
        backup,
        isDirectory: clash!.isDirectory,
        recursive: clash.isDirectory,
      );
    } catch (e) {
      warning = '已完成移动，旧目标备份未清理：$backup（$e）';
    }
  }
  return {
    'message': renameOnly ? '重命名成功' : '移动成功',
    'path': moved,
    if (newName != null) 'newName': name,
    if (warning != null) 'warning': warning,
  };
}

// SAF 句柄不能靠字符串前缀判定父子关系。
Future<void> _rejectDescendant(
  WorkspaceBackend backend,
  String root,
  String target,
) async {
  final pending = [root];
  final visited = <String>{};
  while (pending.isNotEmpty) {
    final dir = pending.removeLast();
    if (!visited.add(dir)) continue;
    if (dir == target) throw const FileEditorError('不能移动到自身、子目录或覆盖上级目录。');
    for (final e in await backend.listDir(dir)) {
      if (e.path == target) throw const FileEditorError('源与目标存在包含关系，无法移动。');
      if (e.isDirectory) pending.add(e.path);
    }
  }
}
