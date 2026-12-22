// Shared helpers for the `@aether/file-editor` built-in MCP server.
//
// Workspace resolution + path navigation + JSON envelope helpers, kept apart
// from the individual tool handlers so each file stays small (企业级 模块化).
//
// SAF caveat: a workspace entry's `path` is an **opaque** `content://` URI —
// never split or build it by string. To navigate a relative `sub_path` we walk
// the directory tree by listing each level and matching child entries by name.

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/features/workspace/application/workspace_backend_provider.dart';
import 'package:aetherlink_flutter/features/workspace/application/workspace_store.dart';
import 'package:aetherlink_flutter/features/workspace/domain/workspace.dart';
import 'package:aetherlink_flutter/features/workspace/domain/workspace_backend.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_tool.dart';
import 'package:aetherlink_flutter/shared/utils/line_diff.dart';

part 'read/recursive_listing.dart';
part 'write/content_processing.dart';
part 'workspace_paths.dart';

/// Thrown by the helpers below to short-circuit a handler with a clean,
/// model-facing error message (turned into an error [McpToolResult]).
class FileEditorError implements Exception {
  const FileEditorError(this.message);
  final String message;
}

const JsonEncoder _prettyJson = JsonEncoder.withIndent('  ');

/// A successful tool result: `{ success: true, data: ... }`.
McpToolResult fileEditorOk(Object? data) =>
    McpToolResult(_prettyJson.convert({'success': true, 'data': data}));

/// A failed tool result: `{ success: false, error: ... }`, flagged as error.
McpToolResult fileEditorError(String message) => McpToolResult(
  _prettyJson.convert({'success': false, 'error': message}),
  isError: true,
);

/// Reads a required string [key] from [args]; throws [FileEditorError] when
/// missing or blank.
String requireString(Map<String, Object?> args, String key) {
  final value = args[key];
  if (value is String && value.trim().isNotEmpty) return value;
  throw FileEditorError('缺少必需参数: $key');
}

/// Reads an optional string [key] from [args]; returns null when absent or
/// blank, and tolerates non-string values by stringifying them (so a model
/// passing the wrong JSON type doesn't blow up with a `CastError`).
String? optionalString(Map<String, Object?> args, String key) {
  final value = args[key];
  if (value == null) return null;
  final s = value is String ? value : value.toString();
  return s.trim().isEmpty ? null : s;
}

/// Reads an optional list-of-strings [key] from [args]. Accepts a JSON array
/// (each element stringified) or a single comma-separated string; returns an
/// empty list when absent. Never throws on a wrong-typed value.
List<String> optionalStringList(Map<String, Object?> args, String key) {
  final value = args[key];
  if (value == null) return const [];
  final Iterable<Object?> raw = value is List
      ? value
      : value.toString().split(',');
  return raw
      .map((e) => e?.toString().trim() ?? '')
      .where((e) => e.isNotEmpty)
      .toList();
}

/// Reads an optional int [key] from [args] (accepts num or numeric string).
int? optionalInt(Map<String, Object?> args, String key) {
  final value = args[key];
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim());
  return null;
}

/// Reads an optional bool [key], defaulting to [fallback].
bool optionalBool(
  Map<String, Object?> args,
  String key, {
  bool fallback = false,
}) {
  final value = args[key];
  if (value is bool) return value;
  if (value is String) {
    final v = value.trim().toLowerCase();
    if (v == 'true') return true;
    if (v == 'false') return false;
  }
  return fallback;
}

/// Serialises a [WorkspaceEntry] for a tool result.
Map<String, Object?> entryJson(WorkspaceEntry e) => {
  'name': e.name,
  'path': e.path,
  'type': e.isDirectory ? 'directory' : 'file',
  'size': e.size,
  'mtime': e.mtime,
  if (e.isHidden) 'isHidden': true,
};

/// Prefixes each line of [content] with its 1-based line number（`N | 内容`，
/// 行号右对齐），starting at [startAt]. Read-tool output only — write tools
/// always take raw content.
String numberLines(String content, {int startAt = 1}) {
  if (content.isEmpty) return content;
  final hasTrailingNewline = content.endsWith('\n');
  final lines =
      (hasTrailingNewline ? content.substring(0, content.length - 1) : content)
          .split('\n');
  final width = '${startAt + lines.length - 1}'.length;
  final buf = StringBuffer();
  for (var i = 0; i < lines.length; i++) {
    buf.write('${'${startAt + i}'.padLeft(width)} | ${lines[i]}');
    if (i < lines.length - 1 || hasTrailingNewline) buf.write('\n');
  }
  return buf.toString();
}
