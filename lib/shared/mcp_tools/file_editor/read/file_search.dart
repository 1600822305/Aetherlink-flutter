part of '../file_editor_read_handlers.dart';

/// `search_files` — search by file name and/or content under `directory`.
/// ripgrep 级参数：`glob` 路径过滤、`case_sensitive`、`context_lines` 上下文、
/// `output_mode`（content / files_with_matches / count）、
/// `max_matches_per_file` 每文件命中条数上限、`offset` 文件级翻页。
/// 每批候选内按 mtime 降序，时间相同时按路径排序。
Future<McpToolResult> searchFiles(
  Ref ref,
  Map<String, Object?> args, {
  bool Function()? isCanceled,
}) async {
  final rawDirectory = requireString(args, 'directory');
  final resolvedDir = await resolvePathArg(ref, args, rawDirectory);
  return searchDirectory(
    resolvedDir.backend,
    resolvedDir.path,
    args,
    reads: ref.read(fileReadStateProvider).reads,
    isCanceled: isCanceled,
  );
}

Future<McpToolResult> searchDirectory(
  WorkspaceBackend backend,
  String directory,
  Map<String, Object?> args, {
  required FileIoQueue reads,
  bool Function()? isCanceled,
}) async {
  final query = requireString(args, 'query');

  final searchType = switch (optionalString(
    args,
    'search_type',
  )?.toLowerCase()) {
    'content' => WorkspaceSearchType.content,
    'both' => WorkspaceSearchType.both,
    _ => WorkspaceSearchType.name,
  };
  final fileTypes = optionalStringList(args, 'file_types');
  final useRegex = optionalBool(args, 'use_regex');
  final caseSensitive = optionalBool(args, 'case_sensitive');
  final contextLines = (optionalInt(args, 'context_lines') ?? 0).clamp(0, 10);
  final maxResults = (optionalInt(args, 'max_results') ?? 200).clamp(1, 1000);
  final perFileLimit =
      (optionalInt(args, 'max_matches_per_file') ?? kMaxMatchesPerFile).clamp(
        1,
        100,
      );
  final offset = (optionalInt(args, 'offset') ?? 0).clamp(0, 1 << 30);
  final outputMode = optionalString(args, 'output_mode') ?? 'content';
  if (!const {'content', 'files_with_matches', 'count'}.contains(outputMode)) {
    throw FileEditorError(
      '无效的 output_mode: $outputMode（可选 content / files_with_matches / count）',
    );
  }

  final glob = optionalString(args, 'glob');
  final RegExp? globPattern;
  if (glob != null) {
    globPattern = globToRegExp(glob);
    if (globPattern == null) throw FileEditorError('无效的 glob 模式: $glob');
  } else {
    globPattern = null;
  }

  final matcher = SearchLineMatcher.tryCreate(
    query,
    useRegex: useRegex,
    caseSensitive: caseSensitive,
  );
  if (matcher == null) {
    throw FileEditorError('无效的正则表达式: $query');
  }

  final contentSearch = searchType != WorkspaceSearchType.name;
  final files = <Map<String, Object?>>[];
  var totalMatches = 0;
  var skipped = 0;
  var hasMore = false;
  var incomplete = false;
  var chars = 0;
  var unreadable = 0;
  final seen = <String>{};
  // 后端只支持前 N 条。固定扩容窗口、窗口内稳定排序，避免翻页扩大
  // 候选集时新加入的高 mtime 文件把上一页重复挤到下一页。
  const kScanLimit = 16384;
  outer:
  for (var limit = 256; ; limit *= 2) {
    if (isCanceled?.call() == true) throw const FileEditorError('搜索已取消');
    final hits =
        contentSearch &&
            !caseSensitive &&
            contextLines == 0 &&
            outputMode != 'files_with_matches' &&
            limit <= 2048
        ? await backend.searchFilesWithMatches(
            directory,
            query,
            searchType: searchType,
            fileTypes: fileTypes,
            maxResults: limit,
            useRegex: useRegex,
            maxMatchesPerFile: outputMode == 'count'
                ? 0
                : perFileLimit.clamp(1, 10),
          )
        : null;
    final byPath = {
      if (hits != null)
        for (final h in hits) h.entry.path: h,
    };
    final candidates = hits == null
        ? await backend.searchFiles(
            directory,
            query,
            searchType: searchType,
            fileTypes: fileTypes,
            maxResults: limit,
            useRegex: useRegex,
          )
        : [for (final h in hits) h.entry];
    final window =
        candidates
            .where(
              (e) =>
                  seen.add(e.path) &&
                  (globPattern == null ||
                      globHits(
                        globPattern,
                        glob!,
                        name: e.name,
                        relPath: relativePathOf(directory, e.path, e.name),
                      )),
            )
            .toList()
          ..sort((a, b) {
            final cmp = b.mtime.compareTo(a.mtime);
            return cmp != 0 ? cmp : a.path.compareTo(b.path);
          });
    for (final e in window) {
      if (isCanceled?.call() == true) throw const FileEditorError('搜索已取消');
      final byName =
          searchType != WorkspaceSearchType.content && matcher.matches(e.name);
      if (caseSensitive && (e.isDirectory || !contentSearch) && !byName) {
        continue;
      }
      if (!caseSensitive && skipped < offset) {
        skipped++;
        continue;
      }
      final json = entryJson(e);
      final hit = byPath[e.path];
      int? count;
      var matches = <LineMatch>[];
      final needsLines =
          contentSearch &&
          !e.isDirectory &&
          (caseSensitive || outputMode != 'files_with_matches');
      if (needsLines) {
        if (hit != null &&
            hit.matchCount != null &&
            (outputMode == 'count' ||
                hit.matches.length >= perFileLimit ||
                hit.matches.length >= hit.matchCount!)) {
          count = hit.matchCount;
          if (outputMode == 'content') {
            matches = [
              for (final m in hit.matches.take(perFileLimit))
                LineMatch(line: m.lineNumber, text: snipMatchLine(m.line)),
            ];
          }
        } else {
          final content = await reads.run(() => _tryRead(backend, e.path));
          if (content == null) {
            unreadable++;
            if (caseSensitive && !byName) continue;
            json['unreadable'] = true;
          } else if (outputMode == 'count') {
            count = countMatchingLines(content, matcher);
          } else {
            matches = findMatchingLines(
              content,
              matcher,
              maxMatches: outputMode == 'files_with_matches'
                  ? 1
                  : perFileLimit + 1,
              contextLines: contextLines,
            );
            count = matches.length;
          }
        }
        if (caseSensitive && !byName && (count ?? 0) == 0) continue;
      }
      if (skipped < offset) {
        skipped++;
        continue;
      }
      if (files.length >= maxResults ||
          (outputMode == 'content' && totalMatches >= kMaxTotalMatches)) {
        hasMore = true;
        break outer;
      }
      if (outputMode == 'count' && count != null) json['matchCount'] = count;
      if (outputMode == 'content' && needsLines) {
        final limit = perFileLimit.clamp(0, kMaxTotalMatches - totalMatches);
        final lines = <Map<String, Object?>>[];
        var used = 0;
        for (final match in matches.take(limit)) {
          final row = match.toJson();
          final length = jsonEncode(row).length;
          if (used + length > 12000 && lines.isNotEmpty) break;
          lines.add(row);
          used += length;
        }
        json['matches'] = lines;
        if ((count ?? 0) > lines.length) json['matchesTruncated'] = true;
      }
      final length = jsonEncode(json).length;
      if (files.isNotEmpty && chars + length > 18000) {
        hasMore = true;
        break outer;
      }
      chars += length;
      if (outputMode == 'count') totalMatches += count ?? 0;
      if (outputMode == 'content') {
        totalMatches += (json['matches'] as List?)?.length ?? 0;
      }
      files.add(json);
    }
    if (candidates.length < limit) break;
    if (limit >= kScanLimit) {
      incomplete = true;
      break;
    }
  }
  return McpToolResult(
    jsonEncode({
      'success': true,
      'data': {
        'directory': directory,
        'query': query,
        'searchType': searchType.name,
        'outputMode': outputMode,
        if (useRegex) 'useRegex': true,
        if (caseSensitive) 'caseSensitive': true,
        if (glob != null) 'glob': glob,
        if (outputMode == 'count') 'totalMatches': totalMatches,
        if (offset > 0) 'offset': offset,
        'count': files.length,
        if (hasMore) 'hasMore': true,
        if (hasMore) 'nextOffset': offset + files.length,
        if (unreadable > 0) 'unreadableCount': unreadable,
        if (incomplete || unreadable > 0) 'incomplete': true,
        if (incomplete)
          'note': '候选达到 $kScanLimit 项，搜索未完成，请缩小 directory 或指定 file_types。',
        'files': files,
      },
    }),
  );
}

/// Best-effort text read for match extraction — null when the file can't be
/// read as text (binary / too large / permission); the entry still rides in
/// the results, just without `matches`.
Future<String?> _tryRead(WorkspaceBackend backend, String path) async {
  try {
    return await backend.readFile(path);
  } catch (_) {
    return null;
  }
}
