import 'package:flutter/material.dart';
import 'package:aetherlink_flutter/features/settings/application/mcp_servers_controller.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';
import 'package:aetherlink_flutter/shared/widgets/app_toast.dart';

Future<bool> confirmMcpServerDeletion(
  BuildContext context,
  McpServers controller,
  McpServer server,
) async {
  try {
    final references = await controller.references(server.id);
    if (!context.mounted) return false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除服务器'),
        content: Text(
          '确定删除「${server.name}」吗？所有对话将无法再使用该服务器，同时会移除 ${references.length} 个智能体档案的接入记录。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return false;
    await controller.remove(
      server.id,
      expected: server,
      expectedReferences: references,
    );
    return true;
  } on McpReconcileException {
    if (context.mounted) AppToast.info(context, '已删除，连接释放失败，请检查运行状态');
    return true;
  } on Object {
    if (context.mounted) AppToast.info(context, '删除失败，请刷新后核对配置和档案接入范围');
    return false;
  }
}
