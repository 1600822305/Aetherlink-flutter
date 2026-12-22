// `@aether/file-editor` built-in MCP server — local execution entry point.
//
// Lets the chat model browse and read the user's workspace through the
// `WorkspaceBackend` (SAF on Android). Tool names/params mirror the original
// AetherLink `@aether/file-editor` server. Read tools run unguarded; write
// tools (write / edit / …) are gated behind the chat layer's
// HITL confirmation gateway (see `fileEditorRiskLevel`).

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/shared/domain/mcp_tool.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/file_editor_read_handlers.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/file_editor_read_state.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/file_editor_support.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/file_editor_write_handlers.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/html_preview_handler.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/read/file_read_delivery.dart';

/// The built-in MCP server name this router serves.
const String kFileEditorServerName = '@aether/file-editor';

/// Risk classification for a `@aether/file-editor` write tool, mirroring the
/// original AetherLink ToolConfirmationService registry. `null` means the tool
/// is read-only and needs no confirmation.
enum FileEditorRisk { medium, high }

/// Maps a [toolName] to its confirmation risk, or `null` when it's read-only.
/// Destructive / whole-file-rewriting ops are [FileEditorRisk.high]; the
/// rest of the mutating ops are [FileEditorRisk.medium].
FileEditorRisk? fileEditorRiskLevel(String toolName) {
  switch (toolName) {
    case 'apply_patch':
    case 'write':
    case 'delete_file':
      return FileEditorRisk.high;
    case 'create_directory':
    case 'move':
    case 'edit':
      return FileEditorRisk.medium;
  }
  return null;
}

/// Whether [toolName] is a `@aether/file-editor` write tool requiring HITL
/// confirmation before it runs.
bool fileEditorNeedsConfirmation(String toolName) =>
    fileEditorRiskLevel(toolName) != null;

/// Runs a `@aether/file-editor` [toolName] with [args], using [ref] to reach
/// the workspace providers. Returns an error [McpToolResult] for unknown tools
/// or backend failures (never throws). [sessionKey] scopes the read-state
/// registry (读取去重 + 陈旧检测) to the calling conversation / agent task.
Future<McpToolResult> runFileEditorTool(
  Ref ref,
  String toolName,
  Map<String, Object?> args, {
  String sessionKey = '',
  FileReadDelivery? delivery,
  bool Function()? isCanceled,
}) async {
  Future<McpToolResult> execute() async {
    if (isCanceled?.call() == true) throw const FileEditorError('操作已取消');
    switch (toolName) {
      case 'read_file_outline':
        return await readFileOutline(ref, args);
      case 'list_files':
        return await listFiles(ref, args, plainTree: delivery != null);
      case 'read_file':
        return await readFile(
          ref,
          args,
          sessionKey: sessionKey,
          delivery: delivery,
          isCanceled: isCanceled,
        );
      case 'search_files':
        return await searchFiles(ref, args, isCanceled: isCanceled);
      case 'write':
        return await writeFile(
          ref,
          args,
          sessionKey: sessionKey,
          requireVisibleRead: delivery != null,
        );
      case 'create_directory':
        return await createDirectory(ref, args);
      case 'move':
        return await moveEntry(ref, args);
      case 'delete_file':
        return await deleteFile(ref, args);
      case 'edit':
        return await editFile(ref, args, sessionKey: sessionKey);
      case 'preview_html':
        return await previewHtml(ref, args);
    }
    return fileEditorError('未知的工具: $toolName');
  }

  try {
    if (toolName == 'apply_patch') {
      if (delivery == null || optionalString(args, 'workspace') == null) {
        throw const FileEditorError('应用补丁需要绑定智能体工作区。');
      }
      final workspace = await resolveWorkspace(ref, args);
      if (workspace.workspace.id != args['workspace']) {
        throw const FileEditorError('绑定工作区已变化，请重新绑定。');
      }
      return await ref
          .read(fileReadStateProvider)
          .mutationsFor(workspace.backend)
          .run(
            () => applyFilePatch(
              ref,
              args,
              workspace,
              session: sessionKey,
              isCanceled: isCanceled,
            ),
          );
    }
    if (fileEditorNeedsConfirmation(toolName)) {
      final backend = await mutationBackend(ref, toolName, args);
      return await ref
          .read(fileReadStateProvider)
          .mutationsFor(backend)
          .run(execute);
    }
    return await execute();
  } on FileEditorError catch (e) {
    return fileEditorError(e.message);
  } catch (e) {
    return fileEditorError('文件编辑工具执行失败: $e');
  }
}
