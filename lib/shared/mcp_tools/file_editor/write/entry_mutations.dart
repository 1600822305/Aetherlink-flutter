part of '../file_editor_write_handlers.dart';

String _entryName(String name) {
  if (name == '.' ||
      name == '..' ||
      name.contains('/') ||
      name.contains('\\') ||
      name.contains('\x00') ||
      name.trim().isEmpty) {
    throw const FileEditorError('文件名必须为单个名称，不能包含路径。');
  }
  return name;
}

/// `delete_file` — delete a file or directory.
///
/// `recursive` defaults to false: deleting a *non-empty* directory needs an
/// explicit `recursive=true` so a single mistaken call can't wipe a whole tree.
/// Files and already-empty directories delete without it.
Future<McpToolResult> deleteFile(Ref ref, Map<String, Object?> args) async {
  final rawPath = requireString(args, 'path');
  final recursive = optionalBool(args, 'recursive');
  final resolved = await resolvePathArg(ref, args, rawPath);
  final backend = resolved.backend;
  final path = resolved.path;

  final isDirectory = (await backend.getFileInfo(path)).isDirectory;
  if (isDirectory && !recursive) {
    final children = await backend.listDir(path);
    if (children.isNotEmpty) {
      throw FileEditorError(
        '目录非空（含 ${children.length} 项）。如确认删除整个目录及其全部内容，请传 recursive=true。',
      );
    }
  }

  final store = ref.read(fileReadStateProvider);
  store.invalidate(store.keyFor(backend, path));
  await backend.delete(path, isDirectory: isDirectory, recursive: recursive);
  return fileEditorOk({
    'message': '删除成功',
    'path': path,
    'type': isDirectory ? 'directory' : 'file',
  });
}

/// `create_directory` — create a directory under an opaque [parent_path]
/// (SAF paths are opaque URIs, so new entries are always parent + name).
Future<McpToolResult> createDirectory(
  Ref ref,
  Map<String, Object?> args,
) async {
  final rawParent = requireString(args, 'parent_path');
  final name = _entryName(requireString(args, 'name'));
  final resolved = await resolvePathArg(ref, args, rawParent);
  final backend = resolved.backend;
  final parentPath = resolved.path;
  final existing = await findChildByName(backend, parentPath, name);
  if (existing != null) {
    if (existing.isDirectory) {
      return fileEditorOk({
        'message': '目录已存在',
        'path': existing.path,
        'created': false,
      });
    }
    throw FileEditorError('「$name」已存在且是一个文件，无法创建同名目录。');
  }
  final created = await backend.createDirectory(parentPath, name);
  return fileEditorOk({'message': '目录创建成功', 'path': created, 'created': true});
}
