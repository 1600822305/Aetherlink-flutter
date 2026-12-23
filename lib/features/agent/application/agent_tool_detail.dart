import 'dart:convert';

import 'package:path/path.dart' as p;

import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_models.dart';
import 'package:aetherlink_flutter/shared/domain/file_patch.dart';

Map<String, dynamic> _object(String? text) {
  if (text == null) {
    return const {};
  }
  try {
    final value = jsonDecode(text);
    return value is Map<String, dynamic> ? value : const {};
  } on FormatException {
    return const {};
  }
}

String? _text(Object? value) =>
    value is String && value.trim().isNotEmpty ? value : null;

bool _isTrue(Object? value) =>
    value == true || (value is String && value.trim().toLowerCase() == 'true');

String? toolCommandText(String toolName, String argsText) {
  if (!const {
    'terminal_execute',
    'terminal_session',
    'run_command',
  }.contains(toolName)) {
    return null;
  }
  return _text(_object(argsText)['command']);
}

List<String> toolChangedFilePaths(
  String toolName,
  String argsText, {
  String? resultText,
}) {
  if (toolName == 'apply_patch') {
    final patch = FilePatch.fromArguments(argsText);
    return patch == null || patch.dryRun ? const [] : patch.paths;
  }
  if (!const {
    'write',
    'edit',
    'move',
    'delete_file',
    'create_directory',
    'pptx_modify',
    'pptx_draft',
    'pptx_render',
    'pptx_edit',
    'pptx_illustrate',
  }.contains(toolName)) {
    return const [];
  }
  final args = _object(argsText);
  if (toolName == 'pptx_edit' && _isTrue(args['dry_run'])) {
    return const [];
  }
  final result = _object(resultText);
  final data = result['success'] == false
      ? const <String, dynamic>{}
      : result['data'] is Map<String, dynamic>
      ? result['data'] as Map<String, dynamic>
      : result;
  final paths = <String>{};
  void add(Object? value) {
    final path = _text(value);
    if (path != null) {
      paths.add(path);
    }
  }

  if (toolName == 'pptx_edit') {
    add(data['source'] ?? args['source']);
    add(data['path'] ?? args['export']);
  } else {
    final resolved = _text(data['path']);
    final path =
        _text(args['path']) ??
        (toolName == 'move' ? _text(args['source_path']) : null) ??
        _text(args['file']);
    final target = toolName == 'pptx_modify'
        ? _text(args['output']) ?? path
        : path;
    add(resolved ?? target);
    if (toolName == 'pptx_render') {
      add(data['previewPath']);
      if (_text(data['previewPath']) == null &&
          args['preview'] == true &&
          path != null &&
          path.endsWith('.pptx')) {
        add('${path.substring(0, path.length - 5)}.preview.html');
      }
    }
    if (resolved == null &&
        path == null &&
        (toolName == 'write' || toolName == 'create_directory')) {
      final parent = _text(args['parent_path']);
      final name = _text(args['name']);
      if (parent != null && name != null && !parent.contains('://')) {
        add(p.posix.join(parent, name));
      }
    }
    if (toolName == 'move') {
      add(path);
      if (resolved == null && path != null && !path.contains('://')) {
        final destination =
            _text(args['destination_path']) ?? p.posix.dirname(path);
        final name = _text(args['new_name']) ?? p.posix.basename(path);
        // 同目录改名时 dirname 是「.」，join 会得到「./b」，规范成「b」。
        add(p.posix.normalize(p.posix.join(destination, name)));
      }
    }
  }
  return paths.toList();
}

List<T> prioritizeToolDiffRepository<T>(
  List<T> files,
  int focusIndex, {
  required String Function(T) repoRootOf,
}) {
  if (focusIndex < 0 || focusIndex >= files.length) {
    return [...files];
  }
  final focused = files[focusIndex];
  final root = repoRootOf(focused);
  return [
    focused,
    for (var i = 0; i < files.length; i++)
      if (i != focusIndex && repoRootOf(files[i]) == root) files[i],
    for (final file in files)
      if (repoRootOf(file) != root) file,
  ];
}

int? findToolDiffFileIndex(
  String path,
  List<String> absolutePaths, {
  required String workspaceRoot,
}) {
  String normalize(String value) =>
      p.posix.normalize(value.replaceAll('\\', '/'));
  if (path.trim().isEmpty || path.contains('://')) {
    return null;
  }
  final normalized = normalize(path);
  if (normalized == '.' || normalized == '~' || normalized.startsWith('~/')) {
    return null;
  }
  final isAbsolute =
      p.posix.isAbsolute(normalized) ||
      RegExp(r'^[A-Za-z]:/').hasMatch(normalized);
  final target = isAbsolute
      ? normalized
      : normalize(p.posix.join(workspaceRoot, normalized));
  final index = absolutePaths.indexWhere((file) => normalize(file) == target);
  return index < 0 ? null : index;
}

/// 明确可能写入本地工作区文件的工具集合（按路径定位目标仓库）。
const Set<String> _kWorkspaceFileWriteTools = {
  'write',
  'edit',
  'move',
  'delete_file',
  'create_directory',
  'pptx_modify',
  'pptx_draft',
  'pptx_render',
  'pptx_edit',
  'pptx_illustrate',
};

/// 明确会执行命令、无法静态定界目标仓库的工具集合。
const Set<String> _kWorkspaceExecTools = {
  'terminal_execute',
  'terminal_session',
  'run_command',
};

/// 明确不修改本地工作区文件的工具集合（只读 + 浏览器/记忆/知识库/设置/媒体/搜索/日历/控制工具）。
const Set<String> _kNonWorkspaceTools = {
  'list_files',
  'read_file',
  'read_file_outline',
  'search_files',
  'preview_html',
  'pptx_check',
  'pptx_read',
  'pptx_outline',
  'pptx_styles',
  'pptx_schema',
  'pptx_snapshot',
  'kb_list',
  'kb_search',
  'kb_read',
  'kb_manage',
  'list_providers',
  'get_provider',
  'toggle_provider',
  'update_provider_config',
  'create_provider',
  'delete_provider',
  'list_models',
  'get_current_model',
  'set_default_model',
  'toggle_model',
  'add_model',
  'delete_model',
  'manage_mcp',
  'skill_manage',
  'read_skill',
  'load_mcp_tools',
  'mcp_bridge',
  'builtin_web_search',
  'search_memory',
  'generate_image',
  'generate_video',
  'get_current_time',
  'calculate',
  'convert_base',
  'convert_unit',
  'statistics',
  'get_calendars',
  'get_calendar_events',
  'create_calendar_event',
  'update_calendar_event',
  'delete_calendar_event',
  'set_alarm',
  'show_alarms',
  'set_timer',
  'searxng_search',
  'searxng_read_url',
  'fetch',
  'metaso_search',
  'metaso_reader',
  'metaso_chat',
  'web_search',
  'update_plan',
  'ask_user',
  'attempt_completion',
  'enter_plan_mode',
  'exit_plan_mode',
};

/// 按工具名与参数判定对工作区检查点的触发范围（与 `isConcurrencySafe` 解耦）。
ToolCheckpointScope resolveToolCheckpointScope(
  String toolName,
  String argsJson,
) {
  if (toolName.startsWith('browser_') ||
      _kNonWorkspaceTools.contains(toolName)) {
    return const ToolCheckpointScope.none();
  }
  if (toolName == 'spawn_subagent') {
    final args = _object(argsJson);
    final type = _text(args['type'])?.trim();
    return type == 'explore'
        ? const ToolCheckpointScope.none()
        : const ToolCheckpointScope.allRepos();
  }
  if (toolName == 'apply_patch') {
    final paths = toolChangedFilePaths(toolName, argsJson);
    return paths.isEmpty
        ? const ToolCheckpointScope.none()
        : ToolCheckpointScope.paths(paths);
  }
  if (_kWorkspaceFileWriteTools.contains(toolName)) {
    final args = _object(argsJson);
    if (toolName == 'pptx_edit' && _isTrue(args['dry_run'])) {
      return const ToolCheckpointScope.none();
    }
    final paths = toolChangedFilePaths(toolName, argsJson);
    return paths.isNotEmpty
        ? ToolCheckpointScope.paths(paths)
        : const ToolCheckpointScope.allRepos();
  }
  if (_kWorkspaceExecTools.contains(toolName)) {
    if (toolName == 'terminal_session') {
      final action = _text(_object(argsJson)['action'])?.trim();
      if (action == 'list' || action == 'output') {
        return const ToolCheckpointScope.none();
      }
    }
    return const ToolCheckpointScope.allRepos();
  }
  return const ToolCheckpointScope.allRepos();
}
