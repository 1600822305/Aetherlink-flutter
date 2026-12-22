part of '../file_editor_read_handlers.dart';

Future<McpToolResult> readFileOutline(
  Ref ref,
  Map<String, Object?> args,
) async {
  final path = requireString(args, 'path');
  final query = optionalString(args, 'query')?.toLowerCase();
  final offset = (optionalInt(args, 'offset') ?? 0).clamp(0, 1 << 30);
  final limit = (optionalInt(args, 'max_results') ?? 100).clamp(1, 200);
  final resolved = await resolvePathArg(ref, args, path);
  final backend = resolved.backend;
  return ref.read(fileReadStateProvider).reads.run(() async {
    final info = await backend.getFileInfo(resolved.path);
    final language = kOutlineLanguages[info.name.split('.').last.toLowerCase()];
    if (language == null || info.isDirectory) {
      throw const FileEditorError('不支持该文件类型，请改用 search_files 和 read_file。');
    }
    if (info.size > 2 * 1024 * 1024) {
      throw const FileEditorError('文件超过 2 MiB，请改用 search_files 定位。');
    }
    final bytes = await backend.readFileBytes(
      resolved.path,
      length: info.size > 0 ? info.size + 1 : 2 * 1024 * 1024 + 1,
    );
    if (bytes.length > 2 * 1024 * 1024) {
      throw const FileEditorError('文件超过 2 MiB，请改用 search_files 定位。');
    }
    if (info.size > 0 && bytes.length != info.size) {
      throw const FileEditorError('文件读取不完整或大小已变化，请重新查看结构。');
    }
    final String text;
    try {
      text = utf8.decode(bytes);
    } on FormatException {
      throw const FileEditorError('只能提取 UTF-8 源码的结构。');
    }
    if (text.contains('\x00')) throw const FileEditorError('不能解析二进制文件。');
    final result = await compute(_scanPage, (
      text: text,
      language: language,
      query: query,
      offset: offset,
      limit: limit,
    ));
    return McpToolResult('文件 $path（$language，结构估计）\n$result');
  });
}

String _scanPage(
  ({String text, String language, String? query, int offset, int limit})
  request,
) {
  final symbols = sourceOutline(request.text, request.language)
      .where(
        (s) =>
            request.query == null ||
            s.name.toLowerCase().contains(request.query!),
      )
      .toList();
  final lineCount = countLines(request.text);
  if (symbols.isEmpty) return '共 $lineCount 行，未识别到匹配声明，请用 search_files 核对。';
  final out = StringBuffer();
  var shown = 0;
  for (final symbol in symbols.skip(request.offset).take(request.limit)) {
    final raw = symbol.label;
    final label = raw.length > 512
        ? '${raw.substring(0, 480)}… L${symbol.start}–${symbol.end}'
        : raw;
    if (out.length + label.length > 12000 && shown > 0) break;
    out.writeln(label);
    shown++;
  }
  final next = request.offset + shown;
  return '共 $lineCount 行，匹配 ${symbols.length} 个声明，本页 $shown 个${next < symbols.length ? '，续查 offset=$next' : ''}\n$out';
}
