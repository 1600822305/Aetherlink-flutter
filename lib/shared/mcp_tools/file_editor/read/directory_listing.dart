part of '../file_editor_read_handlers.dart';

/// `list_files` — list a directory, addressed either by workspace (+
/// optional `sub_path`) or by an opaque `path`; optionally recursive up to
/// `max_depth` levels.
Future<McpToolResult> listFiles(
  Ref ref,
  Map<String, Object?> args, {
  bool plainTree = false,
}) async {
  final String dir;
  final WorkspaceBackend backend;
  String? workspaceName;
  final rawPath = optionalString(args, 'path');
  if (rawPath != null) {
    final resolved = await resolvePathArg(ref, args, rawPath);
    dir = resolved.path;
    backend = resolved.backend;
  } else if (args['workspace'] != null) {
    final resolved = await resolveWorkspace(ref, args);
    backend = resolved.backend;
    workspaceName = resolved.workspace.name;
    dir = await navigateSubPath(
      backend,
      resolved.workspace.root,
      optionalString(args, 'sub_path'),
    );
  } else {
    throw const FileEditorError('缺少参数：workspace 与 path 二选一。');
  }

  final rawPattern = optionalString(args, 'pattern');
  RegExp? pattern;
  if (rawPattern != null) {
    pattern = globToRegExp(rawPattern);
    if (pattern == null) {
      throw FileEditorError('pattern 不是合法的 glob：$rawPattern');
    }
  }
  final sortByMtime = optionalString(args, 'sort') == 'mtime';

  final mode = optionalString(args, 'output_mode') ?? 'list';
  if (mode != 'list' && mode != 'tree') {
    throw const FileEditorError('output_mode 仅支持 list 或 tree');
  }
  final ignored = optionalStringList(args, 'ignore_dirs').toSet();
  final recursive = optionalBool(args, 'recursive', fallback: mode == 'tree');
  final maxDepth = (optionalInt(args, 'max_depth') ?? 3).clamp(1, 10);
  final List<Map<String, Object?>> items;
  var incomplete = false;
  if (recursive) {
    final listing = await listRecursive(
      backend,
      dir,
      maxDepth,
      fileNamePattern: pattern,
      sortByMtime: sortByMtime,
      ignoreDirs: ignored,
    );
    items = listing.entries;
    incomplete = listing.truncated;
  } else {
    final entries =
        (await backend.listDir(dir))
            .where(
              (e) =>
                  (!e.isDirectory || !ignored.contains(e.name)) &&
                  (pattern == null ||
                      (!e.isDirectory && pattern.hasMatch(e.name))),
            )
            .toList()
          ..sort(_dirsFirst);
    items = entries.map(entryJson).toList();
    if (sortByMtime) items.sort(compareEntryTime);
  }
  final offset = (optionalInt(args, 'offset') ?? 0).clamp(0, 1 << 30);
  final limit = (optionalInt(args, 'max_results') ?? 200).clamp(1, 1000);
  final page = <Map<String, Object?>>[];
  var chars = 0;
  for (final e in items.skip(offset).take(limit)) {
    final cost = mode == 'tree'
        ? _relativeEntry(dir, e).length + maxDepth * 4 + 6
        : jsonEncode(e).length;
    if (chars + cost > 18000 && page.isNotEmpty) break;
    page.add(e);
    chars += cost;
  }
  final next = offset + page.length;
  final hasMore = next < items.length;
  final tree = mode == 'tree' ? renderDirectoryTree(dir, page) : null;
  const note = '递归扫描达到上限，请指定子目录继续列出。';
  if (plainTree && tree != null) {
    return McpToolResult(
      '目录 $dir（本页 ${page.length} 项）'
      "${hasMore ? ' 续查 offset=$next' : ''}\n$tree${incomplete ? '\n$note' : ''}",
    );
  }
  return McpToolResult(
    jsonEncode({
      'success': true,
      'data': {
        if (workspaceName != null) 'workspace': workspaceName,
        'path': dir,
        if (recursive) 'recursive': true,
        if (recursive) 'maxDepth': maxDepth,
        if (rawPattern != null) 'pattern': rawPattern,
        'count': items.length,
        'shown': page.length,
        if (incomplete || hasMore) 'truncated': true,
        if (incomplete) 'note': note,
        if (hasMore) 'hasMore': true,
        if (hasMore) 'nextOffset': next,
        if (tree != null) 'tree': tree else 'files': page,
      },
    }),
  );
}

String _relativeEntry(String dir, Map<String, Object?> item) =>
    relativePathOf(dir, item['path'] as String, item['name'] as String);

class _TreeNode {
  final children = <String, _TreeNode>{};
  bool isDirectory = false;
}

String renderDirectoryTree(String dir, List<Map<String, Object?>> entries) {
  final root = _TreeNode();
  for (final e in entries) {
    var node = root;
    for (final name in _relativeEntry(dir, e).split('/')) {
      node = node.children.putIfAbsent(name, _TreeNode.new);
    }
    node.isDirectory = e['type'] == 'directory';
  }
  final out = <String>[];
  void render(_TreeNode parent, String prefix) {
    for (final (i, entry) in parent.children.entries.indexed) {
      final node = entry.value;
      final last = i == parent.children.length - 1;
      final name = entry.key.replaceAll('\n', r'\n').replaceAll('\r', r'\r');
      out.add(
        "$prefix${last ? '└── ' : '├── '}$name${node.isDirectory || node.children.isNotEmpty ? '/' : ''}",
      );
      render(node, "$prefix${last ? '    ' : '│   '}");
    }
  }

  render(root, '');
  return out.join('\n');
}

int _dirsFirst(WorkspaceEntry a, WorkspaceEntry b) {
  if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
  return a.name.compareTo(b.name);
}
