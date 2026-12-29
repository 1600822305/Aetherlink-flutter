import 'package:aetherlink_flutter/shared/mcp_tools/settings/mcp_manage_result.dart';

/// `manage_mcp` 支持的操作名。工具 schema、审批分级与分发共用这一处，
/// 避免新增操作时三处各改一遍而漏改。
class McpManageActions {
  const McpManageActions._();

  static const String list = 'list';
  static const String workspaces = 'workspaces';
  static const String validate = 'validate';
  static const String add = 'add';
  static const String update = 'update';
  static const String toggle = 'toggle';
  static const String remove = 'remove';

  static const List<String> all = [
    list,
    workspaces,
    validate,
    add,
    update,
    toggle,
    remove,
  ];

  /// 只读操作：不写配置、不联网、不启动进程，因此免审批。
  static const Set<String> readOnly = {list, workspaces, validate};

  static bool isKnown(String action) => all.contains(action);
}

/// 解析后的 `manage_mcp` 请求。解析失败不抛异常，返回结构化错误，
/// 让工具层统一按 [McpManageErrorCode.invalidConfig] 回给模型。
class McpManageRequest {
  const McpManageRequest({
    required this.action,
    this.id,
    this.name,
    this.config,
    this.workspace,
    this.enabled,
  });

  final String action;
  final String? id;
  final String? name;
  final Map<String, Object?>? config;
  final String? workspace;
  final bool? enabled;

  bool get hasEnabled => enabled != null;

  /// 审批/执行前用于定位目标的引用（优先稳定 ID）。
  String? get targetRef => id ?? name;

  static ({McpManageRequest? request, McpManageError? error}) parse(
    Map<String, Object?> args,
  ) {
    final rawAction = args['action'];
    if (rawAction is! String || rawAction.trim().isEmpty) {
      return (
        request: null,
        error: const McpManageError(
          code: McpManageErrorCode.invalidConfig,
          message:
              '缺少 action（可用：list/workspaces/validate/add/update/toggle/remove）',
          stage: McpManageStage.parse,
        ),
      );
    }
    final action = rawAction.trim().toLowerCase();
    if (!McpManageActions.isKnown(action)) {
      return (
        request: null,
        error: McpManageError(
          code: McpManageErrorCode.invalidConfig,
          message:
              '未知的 action: $action'
              '（可用：${McpManageActions.all.join('/')}）',
          stage: McpManageStage.parse,
        ),
      );
    }

    final id = _optionalString(args, 'id');
    if (id == null && args.containsKey('id') && args['id'] != null) {
      return (
        request: null,
        error: const McpManageError(
          code: McpManageErrorCode.invalidConfig,
          message: 'id 必须是字符串',
          stage: McpManageStage.parse,
        ),
      );
    }
    final name = _optionalString(args, 'name');
    if (name == null && args.containsKey('name') && args['name'] != null) {
      return (
        request: null,
        error: const McpManageError(
          code: McpManageErrorCode.invalidConfig,
          message: 'name 必须是字符串',
          stage: McpManageStage.parse,
        ),
      );
    }
    final workspace = _optionalString(args, 'workspace');
    if (workspace == null &&
        args.containsKey('workspace') &&
        args['workspace'] != null) {
      return (
        request: null,
        error: const McpManageError(
          code: McpManageErrorCode.invalidConfig,
          message: 'workspace 必须是字符串（id 或名称）',
          stage: McpManageStage.parse,
        ),
      );
    }

    Map<String, Object?>? config;
    final rawConfig = args['config'];
    if (rawConfig != null) {
      if (rawConfig is! Map) {
        return (
          request: null,
          error: const McpManageError(
            code: McpManageErrorCode.invalidConfig,
            message: 'config 必须是对象（格式见内置技能「MCP 服务器管理」）',
            stage: McpManageStage.parse,
          ),
        );
      }
      config = rawConfig.map((k, v) => MapEntry(k.toString(), v));
    }

    bool? enabled;
    final rawEnabled = args['enabled'];
    if (rawEnabled != null || action == McpManageActions.toggle) {
      if (rawEnabled is! bool) {
        return (
          request: null,
          error: const McpManageError(
            code: McpManageErrorCode.invalidConfig,
            message: 'enabled 必须是布尔值（true/false）',
            stage: McpManageStage.parse,
          ),
        );
      }
      enabled = rawEnabled;
    }

    return (
      request: McpManageRequest(
        action: action,
        id: id,
        name: name,
        config: config,
        workspace: workspace,
        enabled: enabled,
      ),
      error: null,
    );
  }

  static String? _optionalString(Map<String, Object?> args, String key) {
    final value = args[key];
    if (value == null) return null;
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
