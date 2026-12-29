import 'dart:convert';

import 'package:aetherlink_flutter/shared/domain/mcp_tool.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_redaction.dart';

/// `manage_mcp` 的结构化错误码（管理工具重构方案 §8.3）。
///
/// 码值是对外契约：模型与界面按码判断下一步，不解析文案。新增码只追加，
/// 不改已有取值。
class McpManageErrorCode {
  const McpManageErrorCode._();

  /// 参数类型或组合非法。
  static const String invalidConfig = 'INVALID_CONFIG';

  /// 目标服务器不存在。
  static const String serverNotFound = 'SERVER_NOT_FOUND';

  /// 名称不唯一，无法确定目标。
  static const String ambiguousTarget = 'AMBIGUOUS_TARGET';

  /// 新名称与已有服务器重复。
  static const String nameConflict = 'NAME_CONFLICT';

  /// 审批后配置发生变化，需要重新确认。
  static const String configConflict = 'CONFIG_CONFLICT';

  /// 当前没有任务档案，无法执行档案操作。
  static const String profileRequired = 'PROFILE_REQUIRED';

  /// 服务器未接入当前档案。
  static const String notAttached = 'NOT_ATTACHED';

  /// 服务器已全局停用。
  static const String serverDisabled = 'SERVER_DISABLED';

  /// 工具被禁用。
  static const String toolDisabled = 'TOOL_DISABLED';

  /// 策略拒绝或用户拒绝。
  static const String permissionDenied = 'PERMISSION_DENIED';

  /// 操作被取消。
  static const String cancelled = 'CANCELLED';

  /// 数据库事务未提交。
  static const String persistenceFailed = 'PERSISTENCE_FAILED';

  /// 配置已提交，连接生命周期操作失败。
  static const String reconcileFailed = 'RECONCILE_FAILED';

  /// 运行环境不可执行。
  static const String workspaceUnavailable = 'WORKSPACE_UNAVAILABLE';

  /// 运行环境中明确缺少程序。
  static const String commandNotFound = 'COMMAND_NOT_FOUND';

  /// 远程服务明确拒绝认证。
  static const String authFailed = 'AUTH_FAILED';

  /// 连接超时。
  static const String connectTimeout = 'CONNECT_TIMEOUT';

  /// 连接断开。
  static const String connectionLost = 'CONNECTION_LOST';

  /// 初始化握手失败。
  static const String handshakeFailed = 'HANDSHAKE_FAILED';

  /// 工具发现失败。
  static const String discoveryFailed = 'DISCOVERY_FAILED';

  /// 缺少可靠分类依据。
  static const String unknownError = 'UNKNOWN_ERROR';
}

/// 失败阶段标识（[McpManageError.stage]）。
class McpManageStage {
  const McpManageStage._();

  static const String parse = 'parse';
  static const String validate = 'validate';
  static const String persist = 'persist';
  static const String reconcile = 'reconcile';
  static const String connect = 'connect';
  static const String handshake = 'handshake';
  static const String discovery = 'discovery';
}

/// 一次失败的可公开描述。[retryable] 只表示条件满足后可再次尝试该步骤，
/// 不代表可以自动重放写入、执行命令或审批。
class McpManageError {
  const McpManageError({
    required this.code,
    required this.message,
    this.stage,
    this.retryable = false,
  });

  final String code;
  final String message;
  final String? stage;
  final bool retryable;

  /// 错误信息只包含可公开字段：文案统一过脱敏。
  Map<String, Object?> toJson() => {
    'code': code,
    'message': redactMcpText(message),
    if (stage != null) 'stage': stage,
    'retryable': retryable,
  };
}

/// 成功结果：与旧调用方保持同一形状（`success` + `data`）。
McpToolResult mcpManageOk(Object? data) => McpToolResult(
  const JsonEncoder.withIndent('  ').convert({'success': true, 'data': data}),
);

/// 失败结果：保留 `success: false`、字符串 `error` 与工具层 `isError`，
/// 新增结构化 `errorInfo`（旧调用方读 `error` 仍可用）。
McpToolResult mcpManageError(McpManageError error, {Object? data}) =>
    McpToolResult(
      jsonEncode({
        'success': false,
        'error': redactMcpText(error.message),
        'errorInfo': error.toJson(),
        if (data != null) 'data': data,
      }),
      isError: true,
    );

/// 查询成功但目标服务器异常时，`data.error` 用的同一套结构。
Map<String, Object?> mcpManageErrorJson(McpManageError error) => error.toJson();
