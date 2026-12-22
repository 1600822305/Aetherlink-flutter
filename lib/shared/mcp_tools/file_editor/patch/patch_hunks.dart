import 'package:aetherlink_flutter/shared/domain/file_patch.dart';

/// 匹配始终基于同一个原始版本。上下文行保留原来的行尾，新增行跟随文件。
String applyPatchHunks(PatchFile file, String original) {
  if (file.action == PatchAction.add) {
    return file.lines.map((line) => '${line.substring(1)}\n').join();
  }
  if (file.lines.isEmpty) return original;
  final eol = original.contains('\r\n') ? '\r\n' : '\n';
  final hasFinalNewline = original.endsWith('\n');
  final raw = original.split('\n');
  if (original.isEmpty || hasFinalNewline) raw.removeLast();
  final source = [
    for (final line in raw)
      line.endsWith('\r') ? line.substring(0, line.length - 1) : line,
  ];
  if (!hasFinalNewline && eol == '\r\n') raw.last += '\r';
  final out = <String>[];
  final rows = file.lines;
  var i = 0;
  var consumed = 0;
  var hunks = 0;
  while (i < rows.length) {
    if (++hunks > 128) throw FormatException('${file.path} 修改块过多，请分批提交。');
    final heading = rows[i++].substring(2).trim();
    final block = <String>[];
    while (i < rows.length && !rows[i].startsWith('@@')) {
      block.add(rows[i++]);
    }
    final atEnd = block.isNotEmpty && block.last == '*** End of File';
    if (atEnd) block.removeLast();
    if (block.contains('*** End of File') ||
        (atEnd && i != rows.length) ||
        !block.any((s) => s.startsWith('+') || s.startsWith('-'))) {
      throw FormatException('${file.path} 第 $hunks 块缺少修改，或文件尾标记位置有误。');
    }
    final before = [
      for (final line in block)
        if (!line.startsWith('+')) line.substring(1),
    ];
    final numbered = _numbered.firstMatch(heading);
    final start = _locate(
      file.path,
      source,
      before,
      heading,
      consumed,
      atEnd,
      numbered,
    );
    if (numbered != null) {
      final newCount = block.where((line) => !line.startsWith('-')).length;
      final newStart = out.length + start - consumed + (newCount == 0 ? 0 : 1);
      if (newStart != int.tryParse(numbered[3]!) ||
          newCount != int.tryParse(numbered[4] ?? '1')) {
        throw FormatException('${file.path} 第 $hunks 块的新行号或行数不符合补丁。');
      }
    }
    out.addAll(raw.getRange(consumed, start));
    consumed = start;
    for (final row in block) {
      if (row.startsWith('+')) {
        out.add(row.substring(1) + (eol == '\r\n' ? '\r' : ''));
      } else {
        if (row.startsWith(' ')) out.add(raw[consumed]);
        consumed++;
      }
    }
  }
  out.addAll(raw.skip(consumed));
  if (out.isEmpty) return '';
  var result = out.join('\n');
  if (hasFinalNewline || original.isEmpty) {
    result += '\n';
  } else if (result.endsWith('\r')) {
    result = result.substring(0, result.length - 1);
  }
  return result;
}

final _numbered = RegExp(r'^-(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@(?: .*)?$');

int _locate(
  String path,
  List<String> source,
  List<String> before,
  String heading,
  int consumed,
  bool atEnd,
  RegExpMatch? numbered,
) {
  int? exact;
  var from = consumed;
  if (numbered != null) {
    final line = int.tryParse(numbered[1]!);
    final count = int.tryParse(numbered[2] ?? '1');
    if (line == null || count != before.length) {
      throw FormatException('$path 行号或旧行数不符合补丁。');
    }
    exact = before.isEmpty ? line : line - 1;
  } else if (heading.isNotEmpty) {
    final anchor = source.indexWhere((s) => s.trim() == heading, consumed);
    if (anchor < 0 ||
        source.indexWhere((s) => s.trim() == heading, anchor + 1) >= 0) {
      throw FormatException('$path 找不到唯一的 @@ 标题，请补充上下文。');
    }
    from = anchor;
  }
  if (before.isEmpty && source.isNotEmpty && !atEnd && exact == null) {
    throw FormatException('$path 纯插入需要上下文或明确行号。');
  }
  if (atEnd) {
    final end = source.length - before.length;
    if (exact != null && exact != end) {
      throw FormatException('$path 指定行号与文件末尾不一致。');
    }
    exact = end;
  }
  if (exact != null && exact < from) throw FormatException('$path 修改块重叠或顺序错误。');
  final last = source.length - before.length;
  int? match;
  var comparisons = 0;
  for (var i = exact ?? from; i <= last; i++) {
    if (exact != null && i != exact) break;
    var ok = true;
    for (var j = 0; j < before.length; j++) {
      if (++comparisons > 2000000) {
        throw FormatException('$path 匹配范围过大，请提供具体行号。');
      }
      if (source[i + j] != before[j]) {
        ok = false;
        break;
      }
    }
    if (!ok) continue;
    if (match != null) throw FormatException('$path 命中多处，请增加上下文或使用带行号的 @@。');
    match = i;
  }
  if (match == null) {
    throw FormatException('$path 找不到原文，请用 read_file 重新确认行号、空白和缩进。');
  }
  return match;
}
