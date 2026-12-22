import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import 'package:aetherlink_flutter/features/workspace/domain/workspace_backend.dart';
import 'package:aetherlink_flutter/features/workspace/domain/workspace_text_ops.dart'
    as text_ops;
import 'package:aetherlink_flutter/shared/domain/mcp_tool.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/file_editor_read_state.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/file_editor_search.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/file_editor_support.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/file_io_queue.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/read/file_read_delivery.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/outline/source_outline.dart';

part 'read/file_outline.dart';
part 'read/directory_listing.dart';
part 'read/file_search.dart';
part 'read/file_page.dart';

Future<McpToolResult> readFile(
  Ref ref,
  Map<String, Object?> args, {
  String sessionKey = '',
  FileReadDelivery? delivery,
  bool Function()? isCanceled,
}) async {
  final store = ref.read(fileReadStateProvider);
  final isNumbered = optionalBool(args, 'line_numbers', fallback: true);
  final files = args['files'];
  if (files != null &&
      (files is! List ||
          files.isEmpty ||
          files.length > kMaxBatchFiles ||
          args['path'] != null)) {
    throw const FileEditorError(
      '请传 path 或 files 数组，批量每次 1–$kMaxBatchFiles 个文件。',
    );
  }
  final requests = files is List ? files : [args];
  final errors = <int, Map<String, Object?>>{};
  final pages = await Future.wait([
    for (final (index, request) in requests.indexed)
      store.reads.run<FilePage?>(() async {
        String? path;
        try {
          if (isCanceled?.call() == true) throw const FileEditorError('读取已取消');
          if (request is! Map) throw const FileEditorError('文件参数必须是对象');
          final item = Map<String, Object?>.from(request);
          path = requireString(item, 'path');
          final start = optionalInt(item, 'start_line') ?? 1;
          final end =
              optionalInt(item, 'end_line') ?? start + kMaxPageLines - 1;
          if (start < 1 || end < start || start > 0x7fffffff) {
            throw FileEditorError('无效的行范围 $start–$end');
          }
          return await _readPage(
            ref,
            args,
            path,
            start,
            end.clamp(
              start,
              (start + kMaxPageLines - 1).clamp(start, 0x7fffffff),
            ),
            isNumbered,
          );
        } catch (e) {
          if (files == null) rethrow;
          errors[index] = {
            'status': 'error',
            'path': path ?? 'files[$index]',
            'error': e is FileEditorError ? e.message : '读取失败: $e',
          };
          return null;
        }
      }),
  ]);
  // 为每个文件的路径、行号范围、续读提示和报错预留空间。
  final overhead = delivery == null
      ? 0
      : pages.whereType<FilePage>().fold<int>(
              0,
              (n, p) => n + p.path.length + 128,
            ) +
            errors.values.fold<int>(0, (n, e) => n + _pageText(e).length + 2);
  final budget = kMaxBatchReadChars - overhead;
  if (budget < pages.whereType<FilePage>().length * (_kMaxLineChars + 64)) {
    throw const FileEditorError('路径或错误信息过长，请减少一次读取的文件数。');
  }
  final budgets = allocateReadBudgets([
    for (final page in pages) page?.length ?? 0,
  ], budget: budget);
  final results = <Map<String, Object?>>[];
  final receipts = <FileReadReceipt>[];
  for (final (index, page) in pages.indexed) {
    if (page == null) {
      results.add(errors[index]!);
      continue;
    }
    final result = page.render(budgets[index]);
    final receipt = result.receipt;
    if (receipt != null) {
      final previous = store.lookup(sessionKey, receipt.key);
      // 智能体由上下文视图去重，返回存根会挤掉上一次真正的原文。
      if (delivery == null &&
          !optionalBool(args, 'force_refresh') &&
          receipt.record.dedupEligible &&
          receipt.record.contentHash != null &&
          previous?.contentHash == receipt.record.contentHash &&
          isDuplicateRead(
            previous,
            mtime: receipt.record.mtime,
            size: receipt.record.size,
            startLine: receipt.record.startLine,
            endLine: receipt.record.endLine,
            withLineNumbers: isNumbered,
          )) {
        results.add({
          if (files != null) 'status': 'success',
          'path': page.path,
          'unchanged': true,
          'note': '内容未变化。需要原文时传 force_refresh=true。',
        });
        continue;
      }
      receipts.add(receipt);
    }
    results.add({if (files != null) 'status': 'success', ...result.data});
  }
  if (isCanceled?.call() == true) throw const FileEditorError('读取已取消');
  if (delivery != null) {
    final text = results.map(_pageText).join('\n\n');
    delivery.stage(text, receipts);
    return McpToolResult(text);
  }
  for (final receipt in receipts) {
    store.record(
      sessionKey,
      receipt.key,
      receipt.record.merge(store.lookup(sessionKey, receipt.key)),
    );
  }
  return fileEditorOk(
    files == null
        ? results.single
        : {
            'count': results.length,
            'successCount': results.length - errors.length,
            'errorCount': errors.length,
            'files': results,
          },
  );
}

String _pageText(Map<String, Object?> data) {
  final path = data['path'];
  if (data['status'] == 'error') return '文件 $path（读取失败）\n${data['error']}';
  final next = data['nextLine'];
  final status = data['complete'] == true ? '完整' : '部分';
  final lines = data['totalLines'] == 0
      ? '空文件'
      : '行 ${data['startLine']}–${data['endLine']} / ${data['totalLines']}';
  return '文件 $path（$lines，$status）'
      '${next == null ? '' : ' 续读 start_line=$next'}'
      '${data['truncation'] == null ? '' : '\n${data['truncation']}'}\n${data['content']}';
}

Future<FilePage> _readPage(
  Ref ref,
  Map<String, Object?> args,
  String rawPath,
  int start,
  int end,
  bool isNumbered,
) async {
  if (rawPath.contains('/agent_tool_outputs/')) {
    final docs = await getApplicationDocumentsDirectory();
    final dir = '${docs.path}/agent_tool_outputs/';
    if (rawPath.startsWith(dir)) {
      final name = rawPath.substring(dir.length);
      if (name.isEmpty ||
          name.contains('/') ||
          name.contains('\\') ||
          name == '..' ||
          await FileSystemEntity.isLink(rawPath)) {
        throw const FileEditorError('无效的工具输出路径');
      }
      final content = await File(rawPath).readAsString();
      final range = text_ops.readFileRange(content, start, end);
      return FilePage.fromRange(
        path: rawPath,
        range: range,
        version: FileReadRecord(
          mtime: 0,
          size: content.length,
          contentHash: range.contentHash,
        ),
        isNumbered: isNumbered,
      );
    }
  }
  final resolved = await resolvePathArg(ref, args, rawPath);
  final backend = resolved.backend;
  final path = resolved.path;
  WorkspaceEntry? info;
  try {
    info = await backend.getFileInfo(path);
  } on UnsupportedError {
    // 只读后端可能没有 stat。
  }
  if (info?.isDirectory == true) {
    throw const FileEditorError('目标是目录，请使用 list_files');
  }
  final String? content = info != null && info.size > kMaxWholeReadBytes
      ? null
      : await backend.readFile(path);
  final range = content == null
      ? await backend.readFileRange(path, start, end)
      : text_ops.readFileRange(content, start, end);
  final version = FileReadRecord(
    mtime: info?.mtime ?? 0,
    size: info?.size ?? 0,
    startLine: start,
    endLine: end.clamp(0, range.totalLines),
    rangeHash: range.rangeHash,
    contentHash: range.contentHash,
  );
  return FilePage.fromRange(
    path: path,
    range: range,
    version: version,
    key: ref.read(fileReadStateProvider).keyFor(backend, path),
    isNumbered: isNumbered,
  );
}
