import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/app/di/mcp_servers_access.dart';
import 'package:aetherlink_flutter/app/di/mcp_connection_access.dart';
import 'package:aetherlink_flutter/app/router/app_router.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_providers.dart';
import 'package:aetherlink_flutter/features/settings/presentation/widgets/model_settings_widgets.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';
import 'package:aetherlink_flutter/shared/mcp_client/connection/mcp_server_runtime.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_redaction.dart';
import 'package:aetherlink_flutter/shared/widgets/app_toast.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_server_kind.dart';

Future<void> showAgentMcpPage(BuildContext context) {
  return Navigator.of(context).push(
    PageRouteBuilder<void>(
      pageBuilder: (_, _, _) => const AgentMcpPage(),
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
    ),
  );
}

class AgentMcpPage extends ConsumerWidget {
  const AgentMcpPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final profileId = ref.watch(selectedAgentProfileIdProvider);
    final profile = ref
        .watch(agentProfilesProvider)
        .where((p) => p.id == profileId)
        .firstOrNull;
    final servers =
        ref.watch(mcpServersProvider).asData?.value ?? const <McpServer>[];
    final external = [
      for (final s in servers)
        if (s.isExternal) s,
    ];
    final selected = profile?.mcpServerIds ?? const <String>{};
    final connected = external.where((s) => selected.contains(s.id)).length;
    final bottomPad = MediaQuery.paddingOf(context).bottom;

    return Scaffold(
      appBar: AppBar(
        backgroundColor: cs.surface,
        foregroundColor: cs.onSurface,
        elevation: 0,
        scrolledUnderElevation: 0,
        shape: Border(bottom: BorderSide(color: theme.dividerColor)),
        title: const Text(
          'MCP',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.w500),
        ),
        actions: [
          IconButton(
            tooltip: 'MCP 服务器设置',
            icon: const Icon(LucideIcons.settings, size: 20),
            onPressed: () => context.push(AppRouter.mcpServerPath),
          ),
        ],
      ),
      body: profile == null
          ? Center(
              child: Text(
                '先在侧边栏选择一个智能体',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
            )
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '仅修改「${profile.emoji} ${profile.name}」的接入范围。全局启停请到右上角设置，启用后可在 Code / Auto 模式使用。',
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontSize: 11,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '$connected 已接入',
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontSize: 11,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: external.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              '没有可接入的 MCP 服务器\n点右上角进入 MCP 服务器设置添加',
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ),
                        )
                      : ListView(
                          padding: EdgeInsets.fromLTRB(
                            16,
                            8,
                            16,
                            24 + bottomPad,
                          ),
                          children: [
                            for (final s in external)
                              _row(
                                context,
                                ref,
                                theme,
                                server: s,
                                profileId: profileId,
                                enabled: selected.contains(s.id),
                              ),
                          ],
                        ),
                ),
              ],
            ),
    );
  }

  Widget _row(
    BuildContext context,
    WidgetRef ref,
    ThemeData theme, {
    required McpServer server,
    required String profileId,
    required bool enabled,
  }) {
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final isStdio = server.isStdio;
    final manager = ref.watch(mcpConnectionManagerProvider);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: isDark
            ? Colors.white.withValues(alpha: 0.04)
            : Colors.black.withValues(alpha: 0.02),
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
          child: Row(
            children: [
              Icon(
                isStdio ? LucideIcons.terminal : LucideIcons.server,
                size: 19,
                color: cs.onSurface.withValues(alpha: 0.65),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      server.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    if (isStdio)
                      // 实时运行状态（订阅连接管理器变更流）：开关关掉进程 /
                      // 进程意外退出都即时反映，不再是静态 UI。
                      StreamBuilder<String>(
                        stream: manager.changes.where((id) => id == server.id),
                        builder: (context, _) {
                          final st = manager.stateOf(server.id);
                          final (label, color) = switch (st.status) {
                            McpServerStatus.running => ('运行中', Colors.green),
                            McpServerStatus.starting => ('启动中', Colors.amber),
                            McpServerStatus.error => ('错误', cs.error),
                            McpServerStatus.stopped => (
                              server.isActive ? '未运行' : '已停用',
                              cs.onSurfaceVariant,
                            ),
                          };
                          final canStart =
                              server.isActive && enabled && st.canStart;
                          final detail = st.error ?? server.command ?? '';
                          return InkWell(
                            onTap: canStart
                                ? () => manager.ensureStarted(server.id)
                                : null,
                            child: Text(
                              'stdio · $label${canStart ? '，点击${st.error == null ? '启动' : '重试'}' : ''} · $detail',
                              maxLines: st.error == null ? 1 : 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontSize: 12,
                                color: color,
                              ),
                            ),
                          );
                        },
                      )
                    else
                      Text(
                        '${server.type.name}'
                        '${server.isActive ? '' : ' · 已停用'}'
                        ' · ${redactMcpUrl(server.baseUrl ?? '')}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontSize: 12,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
              CustomSwitch(
                value: enabled,
                onChanged: (v) async {
                  try {
                    await ref
                        .read(mcpServersProvider.notifier)
                        .setAttached(server, profileId, attach: v);
                    if (v && !server.isActive && context.mounted) {
                      AppToast.info(context, '已接入，服务器仍处于全局停用状态');
                    }
                  } on Object {
                    if (context.mounted) {
                      AppToast.info(context, '接入状态保存失败，请刷新后重试');
                    }
                  }
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
