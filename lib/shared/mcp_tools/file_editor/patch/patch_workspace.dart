part of '../file_editor_write_handlers.dart';

/// 补丁只接受相对路径，逐级查找可同时处理 SAF 句柄与 POSIX 路径。
class _PatchWorkspace {
  _PatchWorkspace(this.backend, this.root, this.isCanceled);
  final WorkspaceBackend backend;
  final String root;
  final bool Function()? isCanceled;

  void checkCancel() {
    if (isCanceled?.call() == true) throw const FileEditorError('补丁已取消');
  }

  Future<WorkspaceEntry?> child(String parent, String name) async {
    final entry = await findChildByName(backend, parent, name);
    if (entry != null &&
        (backend.isProtectedPath(entry.path) ||
            await backend.isSymbolicLink(entry.path))) {
      throw FileEditorError('拒绝操作受保护路径或符号链接：${entry.path}');
    }
    return entry;
  }

  Future<String?> parentOf(String path, {List<_Undo>? undo}) async {
    var parent = root;
    final parts = path.split('/');
    for (final name in parts.take(parts.length - 1)) {
      final dir = await child(parent, name);
      if (dir == null) {
        if (undo == null) return null;
        checkCancel();
        final created = await backend.createDirectory(parent, name);
        undo.add(
          _Undo(created, () async {
            if (backend.isProtectedPath(created) ||
                await backend.isSymbolicLink(created)) {
              throw FileEditorError('目录已变化，保留现场：$created');
            }
            if ((await backend.listDir(created)).isNotEmpty) {
              throw FileEditorError('新建目录非空，未删除：$created');
            }
            await backend.delete(created, isDirectory: true);
          }),
        );
        final actual = await child(parent, name);
        if (actual == null || !actual.isDirectory || actual.path != created) {
          throw FileEditorError('新建目录与目标不符：$created');
        }
        parent = created;
      } else {
        if (!dir.isDirectory) throw FileEditorError('路径中含有同名文件：$name');
        parent = dir.path;
      }
    }
    return parent;
  }

  Future<WorkspaceEntry?> lookup(String path) async {
    final parent = await parentOf(path);
    if (parent == null) return null;
    final file = await child(parent, posixBasename(path));
    if (file?.isDirectory == true) throw FileEditorError('补丁只支持普通文件：$path');
    return file;
  }

  Future<String> read(WorkspaceEntry entry) async {
    if (entry.size > kFileHistoryMaxBytes) {
      throw FileEditorError('${entry.name} 超出补丁单文件 1 MiB 上限');
    }
    final bytes = await backend.readFileBytes(
      entry.path,
      length: entry.size > 0 ? entry.size + 1 : kFileHistoryMaxBytes + 1,
    );
    if (bytes.length > kFileHistoryMaxBytes ||
        entry.size > 0 && bytes.length != entry.size) {
      throw FileEditorError('文件大小变化或超出上限：${entry.path}');
    }
    if (bytes.contains(0)) throw FileEditorError('补丁不能处理二进制文件：${entry.path}');
    try {
      final text = utf8.decode(bytes);
      return bytes.length >= 3 &&
              bytes[0] == 0xef &&
              bytes[1] == 0xbb &&
              bytes[2] == 0xbf
          ? '\ufeff$text'
          : text;
    } on FormatException {
      throw FileEditorError('文件编码不是 UTF-8：${entry.path}');
    }
  }

  Future<WorkspaceEntry> verify(String path, String expected) async {
    final current = await lookup(path);
    if (current == null || await read(current) != expected) {
      throw FileEditorError('$path 内容变化或已不存在。');
    }
    return current;
  }

  Future<String> create(
    String path,
    String content,
    String parent, {
    List<_Undo>? undo,
  }) async {
    final name = posixBasename(path);
    if (await child(parent, name) != null) throw FileEditorError('目标已存在：$path');
    if (undo != null) checkCancel();
    final String created;
    try {
      created = await backend.createFile(parent, name, content: content);
    } catch (_) {
      // 远端可能创建成功后才断连，没有返回句柄时不能擅自删除同名文件。
      undo?.add(
        _Undo(path, () async {
          if (await lookup(path) != null) {
            throw FileEditorError('创建结果不明，请检查 $path');
          }
        }),
      );
      rethrow;
    }
    undo?.add(
      _Undo(created, () async {
        final current = await backend.getFileInfo(created);
        if (current.isDirectory ||
            backend.isProtectedPath(created) ||
            await backend.isSymbolicLink(created) ||
            await read(current) != content) {
          throw FileEditorError('新文件已变化，保留现场：$created');
        }
        await backend.delete(created);
      }),
    );
    if ((await backend.getFileInfo(created)).name != name) {
      throw FileEditorError('后端更改了目标名称，请检查 $created');
    }
    return created;
  }
}

class _Undo {
  const _Undo(this.path, this.restore);
  final String path;
  final Future<void> Function() restore;
}

class _PatchChange {
  const _PatchChange(this.file, this.entry, this.before, this.after);
  final PatchFile file;
  final WorkspaceEntry? entry;
  final String? before;
  final String? after;

  String get target => file.destination ?? file.path;
  int get added => file.lines.where((l) => l.startsWith('+')).length;
  int get removed => after == null
      ? countLines(before!)
      : file.lines.where((l) => l.startsWith('-')).length;

  Map<String, Object?> toJson() => {
    'path': file.path,
    'action': file.action.name,
    if (file.destination != null) 'destination': file.destination,
    'added': added,
    'removed': removed,
  };
}
