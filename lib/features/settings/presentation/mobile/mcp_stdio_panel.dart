import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/app/di/workspace_access.dart';
import 'package:aetherlink_flutter/core/platform/platform_providers.dart';
import 'package:aetherlink_flutter/features/settings/application/mcp_servers_controller.dart';
import 'package:aetherlink_flutter/features/settings/presentation/mobile/mcp_credential_dialog.dart';
import 'package:aetherlink_flutter/features/settings/presentation/mobile/mcp_server_delete_dialog.dart';
import 'package:aetherlink_flutter/features/settings/presentation/mobile/mcp_server_edit_page.dart';
import 'package:aetherlink_flutter/features/settings/presentation/widgets/mcp_server_switch.dart';
import 'package:aetherlink_flutter/shared/widgets/mcp_server_status.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_redaction.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_server_kind.dart';
import 'package:aetherlink_flutter/shared/widgets/app_toast.dart';

/// stdio（移动端）面板的强调色（终端橙）。
const Color kStdioAccent = Color(0xFFFF9800);

/// 同页内其他 tab 的卡片样式：24px 圆角、1px 分隔线描边、surface 填充。
class _StdioCard extends StatelessWidget {
  const _StdioCard({
    required this.child,
    this.padding = const EdgeInsets.all(20),
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: padding,
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: theme.dividerColor),
      ),
      child: child,
    );
  }
}

/// The 终端 stdio tab of the MCP 服务器 settings page — 移动端专用：stdio
/// server 是经工作区后端（proot 容器 / SSH）拉起的本地子进程，这里管配置
/// （命令/参数/环境变量/运行环境）+ 运行状态（状态点/重启/停止/日志）。
class McpStdioTab extends ConsumerWidget {
  const McpStdioTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final servers =
        ref.watch(mcpServersProvider).asData?.value ?? const <McpServer>[];
    final stdio = servers.where((s) => s.isStdio).toList();

    return ListView(
      padding: EdgeInsets.fromLTRB(
        16,
        16,
        16,
        16 + MediaQuery.paddingOf(context).bottom,
      ),
      children: [
        if (stdio.isEmpty)
          _StdioEmptyState(theme: theme)
        else
          _StdioCard(
            padding: EdgeInsets.zero,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < stdio.length; i++) ...[
                  _StdioServerRow(server: stdio[i]),
                  if (i < stdio.length - 1)
                    Divider(height: 1, indent: 16, color: theme.dividerColor),
                ],
              ],
            ),
          ),
        const SizedBox(height: 16),
        _StdioCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(LucideIcons.info, size: 16, color: kStdioAccent),
                  const SizedBox(width: 8),
                  Text(
                    '什么是终端 stdio MCP？',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                'stdio MCP 服务器是运行在终端环境里的本地进程（如 npx -y '
                'some-mcp、uvx some-mcp），通过标准输入/输出通信。需要先在'
                '所选运行环境（proot 容器 / SSH 工作区）里装好 Node / '
                'Python 等运行时。',
                style: theme.textTheme.bodySmall?.copyWith(
                  height: 1.5,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Opens the 添加 stdio 服务器 form and persists the new server on confirm.
Future<void> openAddStdioServer(BuildContext context, WidgetRef ref) async {
  final draft = await showMcpServerEditPage(context, stdioOnly: true);
  if (draft == null) return;
  try {
    await ref.read(mcpServersProvider.notifier).add(draft);
  } on Object catch (error) {
    if (context.mounted) AppToast.info(context, '添加失败：$error');
    return;
  }
  if (context.mounted) AppToast.info(context, '服务器添加成功');
}

class _StdioEmptyState extends ConsumerWidget {
  const _StdioEmptyState({required this.theme});

  final ThemeData theme;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return _StdioCard(
      child: Column(
        children: [
          const Icon(LucideIcons.terminal, size: 48, color: kStdioAccent),
          const SizedBox(height: 16),
          Text(
            '还没有配置 stdio 服务器',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'stdio MCP 服务器在终端环境（proot 容器 / SSH 工作区）里作为本地进程运行',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 20),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: kStdioAccent),
            onPressed: () => openAddStdioServer(context, ref),
            icon: const Icon(LucideIcons.plus, size: 18),
            label: const Text('添加 stdio 服务器'),
          ),
        ],
      ),
    );
  }
}

class _StdioServerRow extends ConsumerWidget {
  const _StdioServerRow({required this.server});
  final McpServer server;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final workspaces = ref.watch(recentWorkspacesViewProvider);
    final workspaceName = workspaces
        .where((w) => w.id == server.workspaceId)
        .map((w) => w.name)
        .firstOrNull;
    // 桌面端未选工作区 = 本机直启，不算配置缺失。
    final isLocal =
        (server.workspaceId?.isEmpty ?? true) &&
        ref.watch(deviceInfoApiProvider).isDesktop;
    final runEnvironment = workspaceName ?? (isLocal ? '本机' : null);

    final commandLine = [
      redactMcpText(server.command ?? ''),
      ...?redactMcpCommandArgs(server.args),
    ].join(' ').trim();

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              onTap: () => _openEdit(context, ref),
              child: Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: kStdioAccent.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: const Icon(
                      LucideIcons.terminal,
                      size: 20,
                      color: kStdioAccent,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          server.name,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        McpStatusLine(server),
                        if (commandLine.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(
                            commandLine,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontFamily: 'monospace',
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                        const SizedBox(height: 2),
                        Text(
                          runEnvironment != null
                              ? '运行环境：$runEnvironment'
                              : '未选择运行环境',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: runEnvironment != null
                                ? theme.colorScheme.onSurfaceVariant
                                : theme.colorScheme.error,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 4),
          McpServerSwitch(server),
          McpServerActions(
            server,
            onEdit: () => _openEdit(context, ref),
            onDelete: () async {
              final deleted = await confirmMcpServerDeletion(
                context,
                ref.read(mcpServersProvider.notifier),
                server,
              );
              if (deleted && context.mounted) AppToast.info(context, '已删除');
            },
          ),
        ],
      ),
    );
  }

  Future<void> _openEdit(BuildContext context, WidgetRef ref) async {
    final updated = await showMcpServerEditPage(
      context,
      initial: server,
      stdioOnly: true,
    );
    if (updated == null || !context.mounted) return;
    if (!await confirmMcpCredentialTransfer(context, server, updated) ||
        !context.mounted) {
      return;
    }
    try {
      await ref
          .read(mcpServersProvider.notifier)
          .edit(updated, expected: server);
    } on Object catch (error) {
      if (context.mounted) AppToast.info(context, '保存失败：$error');
      return;
    }
    if (context.mounted) AppToast.info(context, '已保存');
  }
}
