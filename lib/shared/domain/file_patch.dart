import 'dart:convert';

/// 审批、检查点、执行和界面共用同一份补丁语法，路径不能在批准后再解释。
enum PatchAction { add, update, delete, move }

class PatchFile {
  const PatchFile(this.action, this.path, this.destination, this.lines);
  final PatchAction action;
  final String path;
  final String? destination;
  final List<String> lines;

  String get label => switch (action) {
    PatchAction.add => '新建 $path',
    PatchAction.update => '修改 $path',
    PatchAction.delete => '删除 $path',
    PatchAction.move => '移动 $path → $destination',
  };
  Iterable<String> get paths sync* {
    yield path;
    if (destination != null) yield destination!;
  }
}

class FilePatch {
  const FilePatch._(this.files, this.dryRun);
  factory FilePatch.parse(Map<String, Object?> args) {
    final raw = args['patch'];
    if (raw is! String || raw.length > 512 * 1024) {
      throw const FormatException('需要 patch 字符串，最多 512 Ki 字符。');
    }
    if (args.containsKey('dry_run') && args['dry_run'] is! bool) {
      throw const FormatException('dry_run 必须为布尔值。');
    }
    final rows = raw.trim().replaceAll('\r\n', '\n').split('\n');
    if (rows.length < 3 ||
        rows.first != '*** Begin Patch' ||
        rows.last != '*** End Patch') {
      throw const FormatException(
        '补丁必须以 *** Begin Patch 开始，以 *** End Patch 结束。',
      );
    }
    final files = <PatchFile>[];
    final touched = <String>{};
    String pathOf(String path) {
      final segments = path.split('/');
      if (path.isEmpty ||
          path.length > 1024 ||
          path.startsWith('~') ||
          RegExp(
            r'[:\\\x00-\x1f\x7f\u2028\u2029\u202a-\u202e\u2066-\u2069]',
          ).hasMatch(path) ||
          segments.any(
            (s) =>
                s.isEmpty ||
                s == '.' ||
                s == '..' ||
                s.trim() != s ||
                s.toLowerCase() == '.git',
          )) {
        throw FormatException('只支持工作区内的相对文件路径：$path');
      }
      final key = path.toLowerCase();
      if (touched.any(
        (other) =>
            other == key ||
            other.startsWith('$key/') ||
            key.startsWith('$other/'),
      )) {
        throw FormatException('补丁内路径冲突：$path，请合并同一文件的修改。');
      }
      touched.add(key);
      return path;
    }

    var i = 1;
    final header = RegExp(r'^\*\*\* (Add|Update|Delete) File: (.+)$');
    while (i < rows.length - 1) {
      final m = header.firstMatch(rows[i++]);
      if (m == null) {
        throw FormatException('第 $i 行需要 Add、Update 或 Delete File 标头。');
      }
      if (files.length >= 20) throw const FormatException('每次最多操作 20 个文件。');
      final path = pathOf(m[2]!);
      String? destination;
      if (m[1] == 'Update' && rows[i].startsWith('*** Move to: ')) {
        destination = pathOf(rows[i++].substring('*** Move to: '.length));
      }
      final action = switch (m[1]) {
        'Add' => PatchAction.add,
        'Delete' => PatchAction.delete,
        _ => destination == null ? PatchAction.update : PatchAction.move,
      };
      final start = i;
      while (i < rows.length - 1 &&
          !header.hasMatch(rows[i]) &&
          rows[i].isNotEmpty) {
        final row = rows[i++];
        if (action == PatchAction.delete ||
            (action == PatchAction.add && !row.startsWith('+')) ||
            (action != PatchAction.add &&
                !row.startsWith('+') &&
                !row.startsWith('-') &&
                !row.startsWith(' ') &&
                row != '@@' &&
                !row.startsWith('@@ ') &&
                row != '*** End of File')) {
          throw FormatException('$path 第 $i 行补丁格式错误，每行需带前缀。');
        }
      }
      final lines = rows.sublist(start, i);
      // 文件之间可以留空行，块内的空行必须像其他内容一样带前缀。
      while (i < rows.length - 1 && rows[i].isEmpty) {
        i++;
      }
      if (action == PatchAction.update && lines.isEmpty) {
        throw FormatException('$path 没有修改内容。');
      }
      if ((action == PatchAction.update || action == PatchAction.move) &&
          lines.isNotEmpty &&
          !lines.first.startsWith('@@')) {
        throw FormatException('$path 修改块应以 @@ 开始。');
      }
      files.add(PatchFile(action, path, destination, List.unmodifiable(lines)));
    }
    return FilePatch._(List.unmodifiable(files), args['dry_run'] == true);
  }
  final List<PatchFile> files;
  final bool dryRun;
  List<String> get paths => [for (final file in files) ...file.paths];

  static FilePatch? tryParse(Map<String, Object?> args) {
    try {
      return FilePatch.parse(args);
    } on FormatException {
      return null;
    }
  }

  static FilePatch? fromArguments(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final data = jsonDecode(raw);
      return data is Map<String, dynamic> ? tryParse(data) : null;
    } on FormatException {
      return null;
    }
  }
}
