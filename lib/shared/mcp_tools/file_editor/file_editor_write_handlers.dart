// Write/edit handlers for the `@aether/file-editor` built-in MCP server.
//
// Each handler maps a write tool call to the workspace `WorkspaceBackend`
// (SAF on Android): write / edit / move / delete_file / create_directory.
//
// SAF caveat: a workspace entry's `path` is an **opaque** `content://` URI —
// never split or build it by string. New files are addressed by an opaque
// parent directory + a name, and moves/copies target an opaque parent dir.

import 'dart:convert';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import 'package:aetherlink_flutter/features/workspace/application/workspace_file_history.dart';
import 'package:aetherlink_flutter/features/workspace/domain/workspace_backend.dart';
import 'package:aetherlink_flutter/features/workspace/domain/workspace_text_ops.dart'
    as text_ops;
import 'package:aetherlink_flutter/shared/domain/file_patch.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_tool.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/file_editor_read_state.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/file_editor_support.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/patch/patch_hunks.dart';

part 'patch/patch_transaction.dart';
part 'patch/patch_workspace.dart';
part 'write/write_target.dart';
part 'write/entry_mutations.dart';
part 'write/move_entry.dart';
part 'write/text_edit.dart';
part 'write/write_guard.dart';

/// `write` — create-or-overwrite by `path`（不存在则自动创建，含缺失父目录）,
/// or create by `parent_path` + `name`（兼容旧用法；SAF 不透明句柄只能走这条）.
Future<McpToolResult> writeFile(
  Ref ref,
  Map<String, Object?> args, {
  String sessionKey = '',
  bool requireVisibleRead = false,
}) async {
  final rawPath = optionalString(args, 'path');
  final isLegacy = rawPath == null;
  if (rawPath != null &&
      (args['parent_path'] != null || args['name'] != null)) {
    throw const FileEditorError('path 与 parent_path + name 只能选择一种。');
  }
  final raw = args['content'];
  if (raw == null) throw const FileEditorError('缺少必需参数: content');
  final processed = processIncomingContent(
    raw is String ? raw : raw.toString(),
  );

  // Truncation guard — catch a silently shortened body. Fires when the content
  // is well under the model's own declared `line_count`, OR when it carries a
  // "// rest of code unchanged"-style omission marker (which is suspicious at
  // any length). Either way the model is told to send full content or use
  // `edit` instead of overwriting with a partial file.
  final expected = optionalInt(args, 'line_count');
  final actual = countLines(processed);
  final wayShort = expected != null && expected > 0 && actual < expected * 0.8;
  // A strong "rest of code unchanged" marker blocks on its own; a bare `// ...`
  // ellipsis only when the content is also far shorter than declared.
  final omitted =
      detectStrongCodeOmission(processed) ||
      (wayShort && detectCodeOmission(processed));
  if (wayShort || omitted) {
    final hint = expected != null && expected > 0
        ? '（实际 $actual 行，预期 $expected 行）'
        : '（实际 $actual 行）';
    throw FileEditorError(
      '内容可能被截断$hint：${omitted ? '检测到代码省略标记（如 "// rest of code unchanged"）；' : ''}'
      '请提供完整文件内容，或改用 edit 做增量修改。'
      '${!omitted && wayShort ? '如确认内容完整、只是 line_count 估计有误，可去掉 line_count 重试。' : ''}',
    );
  }

  final WriteTarget target;
  if (rawPath != null) {
    target = await resolveWriteTarget(ref, args, rawPath);
  } else {
    final parent = requireString(args, 'parent_path');
    final name = _entryName(requireString(args, 'name'));
    if (parent.contains('://')) {
      final resolved = await resolvePathArg(ref, args, parent);
      target = await locateOpaqueWriteTarget(
        resolved.backend,
        resolved.path,
        name,
      );
    } else {
      final combined = parent.endsWith('/') ? '$parent$name' : '$parent/$name';
      target = await resolveWriteTarget(ref, args, combined);
    }
  }
  final backend = target.backend;
  final existing = target.existing;
  if (existing == null) {
    final created = await materializeWriteTarget(target, processed);
    await _refreshReadState(ref, backend, sessionKey, created, processed);
    return fileEditorOk({
      'message': '文件创建成功',
      'path': created,
      'totalLines': countLines(processed),
      if (isLegacy) 'overwritten': false,
      if (target.missingDirs.isNotEmpty)
        'createdDirs': target.missingDirs.join('/'),
    });
  }
  if (!optionalBool(args, 'overwrite', fallback: !isLegacy)) {
    throw FileEditorError('「${existing.name}」已存在，已禁止覆盖。');
  }
  final path = existing.path;
  final old = await _readForChange(
    ref,
    backend,
    sessionKey,
    path,
    requireFullRead: true,
    requireVisibleRead: requireVisibleRead,
  );
  await _commitChange(
    ref,
    backend,
    sessionKey,
    path,
    old,
    processed,
    source: '智能体写入',
  );
  return fileEditorOk({
    'message': '文件更新成功',
    'path': path,
    'totalLines': countLines(processed),
    if (isLegacy) 'overwritten': true,
    ...?diffSummaryJson(old, processed),
  });
}
