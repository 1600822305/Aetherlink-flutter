import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/features/settings/application/mcp_servers_controller.dart';
import 'package:aetherlink_flutter/features/settings/presentation/widgets/model_settings_widgets.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';
import 'package:aetherlink_flutter/shared/widgets/app_toast.dart';

class McpServerSwitch extends ConsumerWidget {
  const McpServerSwitch(this.server, {super.key});

  final McpServer server;

  @override
  Widget build(BuildContext context, WidgetRef ref) => CustomSwitch(
    value: server.isActive,
    onChanged: (enabled) async {
      try {
        await ref
            .read(mcpServersProvider.notifier)
            .toggleActive(server.id, isActive: enabled, expected: server);
      } on McpReconcileException {
        if (context.mounted) AppToast.info(context, '开关已保存，连接更新失败，请检查运行状态');
      } on McpConfigConflictException {
        if (context.mounted) AppToast.info(context, '配置已变更，请核对目标后重试');
      } on Object {
        if (context.mounted) AppToast.info(context, '全局开关更新失败，请核对已保存状态');
      }
    },
  );
}
