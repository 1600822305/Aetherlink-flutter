part of '../file_editor_write_handlers.dart';

/// `edit` — search-and-replace literal or regex text, one pair
/// (`search`/`replace`) or a batch (`edits` array). The whole call is atomic:
/// every edit is applied in memory in order and the file is written once —
/// any failure leaves the file untouched.
///
/// Safety semantics (mirrors a uniqueness-guarded editor):
/// - `replace_all` defaults to **false**; a single-replacement edit whose
///   search hits more than once is rejected, so the model can't silently
///   change the wrong occurrence — it must add context or opt into
///   `replace_all=true`. Each `edits` element may carry its own
///   `replace_all`, falling back to the top-level flag.
/// - a search with zero hits is an error (not a silent no-op).
/// - a literal edit whose `replace` equals `search` is rejected up front —
///   it would report "替换完成" while changing nothing.
Future<McpToolResult> editFile(
  Ref ref,
  Map<String, Object?> args, {
  String sessionKey = '',
}) async {
  final path = requireString(args, 'path');
  final isRegex = optionalBool(args, 'is_regex');
  final globalReplaceAll = optionalBool(args, 'replace_all');
  final caseSensitive = optionalBool(args, 'case_sensitive', fallback: true);

  final edits = <({String search, String replace, bool replaceAll})>[];
  final rawEdits = args['edits'];
  if (rawEdits is List && rawEdits.isNotEmpty) {
    for (final item in rawEdits) {
      if (item is! Map) {
        throw const FileEditorError('edits 数组的元素必须是 {search, replace} 对象');
      }
      final m = item.map((k, v) => MapEntry(k.toString(), v as Object?));
      final search = optionalString(m, 'search');
      final rawReplace = m['replace'];
      if (search == null || search.isEmpty) {
        throw const FileEditorError('edits 元素缺少必需参数: search');
      }
      if (rawReplace == null) {
        throw const FileEditorError('edits 元素缺少必需参数: replace');
      }
      edits.add((
        search: search,
        replace: rawReplace is String ? rawReplace : rawReplace.toString(),
        replaceAll: m.containsKey('replace_all')
            ? optionalBool(m, 'replace_all')
            : globalReplaceAll,
      ));
    }
  } else {
    final search = requireString(args, 'search');
    final raw = args['replace'];
    if (raw == null) throw const FileEditorError('缺少必需参数: replace');
    edits.add((
      search: search,
      replace: raw is String ? raw : raw.toString(),
      replaceAll: globalReplaceAll,
    ));
  }

  for (var i = 0; i < edits.length; i++) {
    if (!isRegex && edits[i].search == edits[i].replace) {
      final label = edits.length > 1 ? '第 ${i + 1} 个 edit 的 ' : '';
      throw FileEditorError(
        '${label}replace 与 search 完全相同，替换不会改变文件，未做任何修改。'
        '请提供与原文不同的 replace 内容。',
      );
    }
  }

  final resolved = await resolvePathArg(ref, args, path);
  final backend = resolved.backend;
  final resolvedPath = resolved.path;
  var content = await _readForChange(ref, backend, sessionKey, resolvedPath);
  final original = content;
  var total = 0;
  var recovered = 0;

  for (var i = 0; i < edits.length; i++) {
    final edit = edits[i];
    final label = edits.length > 1 ? '第 ${i + 1} 个 edit 的 ' : '';
    // 单次全量扫描同时完成计数与替换：命中 1 处时全量替换结果与单处
    // 替换结果相同；命中多处且未开 replace_all 时直接报错，无需重跑。
    var search = edit.search;
    var counted = text_ops.replaceInFile(
      content,
      search,
      edit.replace,
      isRegex: isRegex,
      replaceAll: true,
      caseSensitive: caseSensitive,
    );
    if (counted.replacements == 0 && !isRegex) {
      // 模糊匹配恢复：弯引号/行尾空白导致的精确失配，改用文件里的
      // 实际文本重试（对标 Claude Code 的 findActualString）。
      final actual = text_ops.findFlexibleSearch(content, search);
      if (actual != null && actual != edit.replace) {
        search = actual;
        counted = text_ops.replaceInFile(
          content,
          search,
          edit.replace,
          isRegex: false,
          replaceAll: true,
          caseSensitive: caseSensitive,
        );
        if (counted.replacements > 0) recovered++;
      }
    }
    if (counted.replacements == 0) {
      final hint = isRegex
          ? null
          : text_ops.searchMissHint(content, edit.search);
      throw FileEditorError(
        '${label}search 内容命中 0 处，未做任何修改。'
        '${hint ?? '请用 read_file 确认最新内容（含缩进/空白，不含行号前缀）后重试。'}',
      );
    }
    if (!edit.replaceAll && counted.replacements > 1) {
      throw FileEditorError(
        '${label}search 内容命中 ${counted.replacements} 处，无法确定要替换哪一处，未做任何修改。'
        '请在 search 里加入更多上下文使其唯一，或明确传 replace_all=true 全部替换。',
      );
    }
    content = counted.newContent;
    total += counted.replacements;
  }

  await _commitChange(
    ref,
    backend,
    sessionKey,
    resolvedPath,
    original,
    content,
    source: '智能体编辑',
  );
  return fileEditorOk({
    'message':
        '替换完成（$total 处${edits.length > 1 ? '，${edits.length} 个 edit' : ''}）'
        '${recovered > 0 ? '；其中 $recovered 处通过弯引号/行尾空白模糊匹配恢复，'
                  '已按文件实际文本替换' : ''}',
    'path': resolvedPath,
    'replacements': total,
    if (edits.length > 1) 'edits': edits.length,
    ...?diffSummaryJson(original, content),
  });
}
