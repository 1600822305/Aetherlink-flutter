part of '../file_editor_read_handlers.dart';

const int kMaxBatchFiles = 20;
const int kMaxBatchReadChars = 60000;
const int kMaxFileReadChars = 20000;
const int kMaxPageLines = 500;
const int kMaxWholeReadBytes = 512 * 1024;
const int _kMaxLineChars = 2000;

/// 先按行裁出候选页，再按批内配额缩短，避免同时保留多份完整文件。
class FilePage {
  FilePage._(
    this.path,
    this.start,
    this.total,
    this.lines,
    this.clipped,
    this.version,
    this.key,
    this.isNumbered,
  );

  factory FilePage.fromRange({
    required String path,
    required WorkspaceFileRange range,
    required FileReadRecord version,
    String? key,
    bool isNumbered = true,
  }) {
    final start = range.startLine;
    if (start > range.totalLines && !(start == 1 && range.totalLines == 0)) {
      throw FileEditorError('起始行 $start 超出文件范围（共 ${range.totalLines} 行）');
    }
    final lines = <String>[];
    final clipped = <int>{};
    final text = range.content;
    final width = range.totalLines.toString().length;
    var chars = 0;
    var offset = 0;
    while (offset < text.length && lines.length < kMaxPageLines) {
      final lf = text.indexOf('\n', offset);
      final end = lf == -1 ? text.length : lf + 1;
      final line = start + lines.length;
      final prefix = isNumbered ? '${line.toString().padLeft(width)} | ' : '';
      final hasCr = lf > offset && text.codeUnitAt(lf - 1) == 13;
      final bodyEnd = lf < 0 ? end : lf - (hasCr ? 1 : 0);
      final isClipped = bodyEnd - offset > _kMaxLineChars;
      var stop = offset + _kMaxLineChars;
      if (isClipped && (text.codeUnitAt(stop - 1) & 0xfc00) == 0xd800) stop--;
      final body = isClipped
          ? '${text.substring(offset, stop)}…[该行过长已截断]${text.substring(bodyEnd, end)}'
          : text.substring(offset, end);
      if (chars + prefix.length + body.length > kMaxFileReadChars) break;
      if (isClipped) clipped.add(line);
      lines.add('$prefix$body');
      chars += prefix.length + body.length;
      offset = end;
    }
    if (lines.isEmpty && range.totalLines != 0) {
      throw const FileEditorError('后端未返回请求的行，请重新读取。');
    }
    return FilePage._(
      path,
      start,
      range.totalLines,
      lines,
      clipped,
      version,
      key,
      isNumbered,
    );
  }

  final String path;
  final int start;
  final int total;
  final List<String> lines;
  final Set<int> clipped;
  final FileReadRecord version;
  final String? key;
  final bool isNumbered;

  int get length => lines.fold(0, (n, line) => n + line.length);

  ({Map<String, Object?> data, FileReadReceipt? receipt}) render(int budget) {
    final out = StringBuffer();
    var end = start - 1;
    final coverage = <({int start, int end})>[];
    var visibleStart = start;
    for (final line in lines) {
      if (out.length + line.length > budget) break;
      out.write(line);
      end++;
      if (clipped.contains(end)) {
        if (visibleStart < end) {
          coverage.add((start: visibleStart, end: end - 1));
        }
        visibleStart = end + 1;
      }
    }
    if (visibleStart <= end) coverage.add((start: visibleStart, end: end));
    final hasClipped = clipped.any((n) => n <= end);
    final record = FileReadRecord(
      size: version.size,
      mtime: version.mtime,
      contentHash: version.contentHash,
      startLine: start,
      endLine: end,
      totalLines: total,
      withLineNumbers: isNumbered,
      coverage: coverage,
      rangeHash: version.rangeHash,
      guardEndLine: version.endLine,
      dedupEligible: !hasClipped && end == total && start == 1,
    );
    return (
      data: {
        'path': path,
        'startLine': start,
        'endLine': end,
        'totalLines': total,
        'content': out.toString(),
        'complete': !record.isPartialView,
        if (end < total) 'nextLine': end + 1,
        if (hasClipped) 'truncation': '长行超过 $_kMaxLineChars 字符，已截断，不可整文件覆盖。',
        if (isNumbered) 'note': '行号前缀不属于文件内容。',
        if (version.rangeHash != null && end == version.endLine && !hasClipped)
          'rangeHash': version.rangeHash,
      },
      receipt: key == null ? null : (key: key!, record: record),
    );
  }
}

/// 按需求升序分水位，小文件剩余额度由其余文件均分。
List<int> allocateReadBudgets(
  List<int> lengths, {
  int budget = kMaxBatchReadChars,
}) {
  final order = List<int>.generate(lengths.length, (i) => i)
    ..sort((a, b) => lengths[a].compareTo(lengths[b]));
  final result = List<int>.filled(lengths.length, 0);
  for (var i = 0; i < order.length; i++) {
    final index = order[i];
    final allocated = lengths[index].clamp(0, budget ~/ (order.length - i));
    result[index] = allocated;
    budget -= allocated;
  }
  return result;
}
