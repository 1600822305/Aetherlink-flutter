import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/app/di/mcp_management_access.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/mcp_manage_request.dart';

/// 审批前生成的目标快照：执行前用它复核，消除「用户看到的目标」与「实际
/// 执行时的目标」在等待审批期间发生的偏离（管理工具重构方案 §6.1）。
class McpApprovalSnapshot {
  const McpApprovalSnapshot({required this.action, this.server});

  final String action;

  /// 审批时看到的目标服务器；`add` 没有既有目标，为 null。
  final McpServer? server;
}

/// 为 `manage_mcp` 的写操作捕获审批快照（只读，不写配置、不建连）。
///
/// 只读操作返回 null；目标无法唯一定位时也返回 null，由执行阶段按最新配置
/// 重新定位并报出结构化错误。
Future<McpApprovalSnapshot?> captureMcpApprovalSnapshot(
  Ref ref,
  Map<String, Object?> args,
) async {
  final request = McpManageRequest.parse(args).request;
  if (request == null) return null;
  if (McpManageActions.readOnly.contains(request.action)) return null;
  if (request.action == McpManageActions.add) {
    return McpApprovalSnapshot(action: request.action);
  }
  try {
    final servers = await McpManagementService(ref).listExternal();
    final located = McpManagementService.locate(
      servers,
      id: request.id,
      name: request.name,
    );
    return McpApprovalSnapshot(action: request.action, server: located.server);
  } on Object {
    // 读取失败时不生成快照：执行阶段会按最新配置重新定位并报错。
    return null;
  }
}
