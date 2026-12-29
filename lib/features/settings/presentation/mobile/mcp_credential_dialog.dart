import 'package:flutter/material.dart';

import 'package:aetherlink_flutter/features/settings/domain/mcp_config_validator.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_server_kind.dart';
import 'package:aetherlink_flutter/shared/widgets/app_confirm_dialog.dart';

Future<bool> confirmMcpCredentialTransfer(
  BuildContext context,
  McpServer old,
  McpServer next,
) async {
  final keys = reusedMcpCredentialKeys(old, next);
  if (keys.isEmpty) return true;
  final uri = Uri.tryParse(next.baseUrl ?? '');
  final target = next.isHttp
      ? uri != null &&
                (uri.scheme == 'http' || uri.scheme == 'https') &&
                uri.host.isNotEmpty
            ? uri.origin
            : '新地址'
      : next.workspaceId ?? '本机';
  return showAppConfirmDialog(
    context,
    title: '确认凭据去向',
    message: '目标已变更。继续将允许「$target」使用原配置中的 ${keys.join('、')}。如果不确定，请取消并移除这些字段。',
    confirmLabel: '允许使用',
  );
}
