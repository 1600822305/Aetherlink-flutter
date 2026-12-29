import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/app/di/mcp_connection_access.dart';
import 'package:aetherlink_flutter/app/di/mcp_servers_access.dart';
import 'package:aetherlink_flutter/app/di/mcp_status_access.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';
import 'package:aetherlink_flutter/shared/mcp_client/connection/mcp_connection_manager.dart';
import 'package:aetherlink_flutter/shared/mcp_client/connection/mcp_server_runtime.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_exceptions.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_server_kind.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/mcp_manage_result.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/mcp_manage_diagnostics.dart';
import 'package:aetherlink_flutter/shared/widgets/app_confirm_dialog.dart';
import 'package:aetherlink_flutter/shared/widgets/app_toast.dart';

class McpStatusLine extends ConsumerWidget {
  const McpStatusLine(
    this.server, {
    this.isAttached = false,
    this.source,
    super.key,
  });
  final McpServer server;
  final bool isAttached;
  final String? source;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final green = isDark ? Colors.green.shade300 : Colors.green.shade800;
    final amber = isDark ? Colors.amber.shade300 : Colors.orange.shade900;
    final view = server.isActive ? ref.watch(mcpRuntimeProvider(server)) : null;
    final (label, color) = switch (view?.state.status) {
      null when isAttached => ('全局已停用', amber),
      null => ('已停用', cs.onSurfaceVariant),
      McpServerStatus.starting => (server.isStdio ? '启动中' : '连接中', cs.primary),
      McpServerStatus.stopped => (
        server.isStdio ? '未启动' : '按需连接',
        cs.onSurfaceVariant,
      ),
      McpServerStatus.error => (
        _errorLabel(view!.error?.code, server.isStdio),
        cs.error,
      ),
      McpServerStatus.running when view!.failure != null => (
        '获取工具失败',
        cs.error,
      ),
      McpServerStatus.running when view!.toolCount == 0 => ('无可用工具', amber),
      McpServerStatus.running => (server.isStdio ? '运行中' : '已连接', green),
    };
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.circle, size: 7, color: color),
        const SizedBox(width: 5),
        Flexible(
          child: Text.rich(
            TextSpan(
              text: label,
              children: [
                if (source != null)
                  TextSpan(
                    text: '  $source',
                    style: TextStyle(
                      color: cs.onSurfaceVariant,
                      fontWeight: FontWeight.normal,
                    ),
                  ),
              ],
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: color,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ],
    );
  }
}

String _errorLabel(String? code, bool isStdio) => switch (code) {
  McpManageErrorCode.authFailed => '认证失败',
  McpManageErrorCode.workspaceUnavailable => '工作区不可用',
  McpManageErrorCode.commandNotFound => '找不到程序',
  McpManageErrorCode.connectTimeout => '连接超时',
  McpManageErrorCode.handshakeFailed => '握手失败',
  McpManageErrorCode.connectionLost => '连接中断',
  _ => isStdio ? '启动失败' : '连接失败',
};

class McpServerActions extends ConsumerStatefulWidget {
  const McpServerActions(this.server, {this.onEdit, this.onDelete, super.key});
  final McpServer server;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;

  @override
  ConsumerState<McpServerActions> createState() => _McpServerActionsState();
}

class _McpServerActionsState extends ConsumerState<McpServerActions> {
  Completer<void>? _cancel;

  @override
  void dispose() {
    if (_cancel?.isCompleted == false) _cancel!.complete();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_cancel != null) {
      return IconButton(
        tooltip: '取消等待',
        icon: const Icon(LucideIcons.circleStop),
        onPressed: () {
          if (_cancel?.isCompleted == false) _cancel!.complete();
        },
      );
    }
    final server = widget.server;
    return PopupMenuButton<String>(
      tooltip: '更多操作',
      popUpAnimationStyle: AnimationStyle.noAnimation,
      icon: const Icon(LucideIcons.ellipsisVertical, size: 19),
      onSelected: _act,
      itemBuilder: (_) {
        final state = ref
            .read(mcpConnectionManagerProvider)
            .stateOf(server.id, includeLogs: false);
        return [
          const PopupMenuItem(value: 'test', child: Text('测试连接')),
          if (server.isActive && state.canStart && server.isStdio)
            const PopupMenuItem(value: 'start', child: Text('启动')),
          if (server.isActive && !state.canStart) ...[
            PopupMenuItem(
              value: 'restart',
              child: Text(server.isStdio ? '重启' : '重新连接'),
            ),
            PopupMenuItem(
              value: 'stop',
              child: Text(server.isStdio ? '停止' : '断开连接'),
            ),
          ],
          const PopupMenuItem(value: 'logs', child: Text('查看日志')),
          if (widget.onEdit != null)
            const PopupMenuItem(value: 'edit', child: Text('编辑')),
          if (widget.onDelete != null)
            const PopupMenuItem(value: 'delete', child: Text('删除')),
        ];
      },
    );
  }

  Future<void> _act(String action) async {
    final server = widget.server;
    if (action == 'edit') return widget.onEdit?.call();
    if (action == 'delete') return widget.onDelete?.call();
    final pool = ref.read(mcpConnectionManagerProvider);
    if (action == 'logs') {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (_) => _McpLogSheet(server: server, pool: pool),
      );
      return;
    }
    if (action == 'restart' || action == 'stop') {
      final verb = action == 'restart'
          ? (server.isStdio ? '重启' : '重新连接')
          : (server.isStdio ? '停止' : '断开');
      final approved = await showAppConfirmDialog(
        context,
        title: '$verb「${server.name}」？',
        message: '其他正在使用这台服务器的对话也会断开。',
      );
      if (!approved || !mounted) return;
    }
    if (!(ref.read(mcpServersProvider).asData?.value.contains(server) ??
        false)) {
      AppToast.info(context, '配置已变更，请重新选择服务器');
      return;
    }
    final cancel = Completer<void>();
    setState(() => _cancel = cancel);
    try {
      if (action == 'stop') {
        await pool.closeServer(server);
        if (mounted) AppToast.info(context, server.isStdio ? '已停止' : '已断开连接');
        return;
      }
      final result = await pool.probe(
        server,
        isolated: !server.isActive,
        restart: action == 'restart',
        cancelSignal: cancel.future,
      );
      if (!mounted) return;
      final label = switch (action) {
        'start' => '已启动',
        'restart' => server.isStdio ? '已重启' : '已重新连接',
        _ => '连接成功',
      };
      AppToast.info(
        context,
        '$label · ${result.tools.length} 个可用工具 · ${result.elapsedMs} ms',
      );
    } on McpCancelledException {
      if (mounted) AppToast.info(context, '已取消等待');
    } on McpProbeFailure catch (failure) {
      if (!mounted) return;
      final error = mcpDiagnosticError(failure.cause, failure.stage);
      AppToast.info(context, error.message);
    } on Object {
      if (mounted) AppToast.info(context, '操作未完成，请核对配置和日志');
    } finally {
      if (mounted) setState(() => _cancel = null);
    }
  }
}

class _McpLogSheet extends StatelessWidget {
  const _McpLogSheet({required this.server, required this.pool});
  final McpServer server;
  final McpConnectionManager pool;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.bodySmall?.copyWith(
      fontFamily: 'monospace',
      height: 1.5,
    );
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .65,
        ),
        child: StreamBuilder<String>(
          stream: pool.changes.where((id) => id == server.id),
          builder: (context, _) {
            final state = pool.localLogOf(server.id);
            final error = state.error;
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
                  child: Row(
                    children: [
                      Icon(
                        LucideIcons.scrollText,
                        size: 20,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${server.name} · ${server.isStdio ? '进程日志' : '连接日志'}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(child: McpStatusLine(server)),
                    ],
                  ),
                ),
                const Divider(height: 1),
                if (state.logs.isEmpty && error == null)
                  const Padding(
                    padding: EdgeInsets.all(32),
                    child: Text('暂无日志'),
                  )
                else
                  Flexible(
                    child: SelectionArea(
                      child: ListView(
                        shrinkWrap: true,
                        reverse: true,
                        padding: const EdgeInsets.all(16),
                        children: [
                          if (error != null)
                            Text(
                              error,
                              style: style?.copyWith(
                                color: theme.colorScheme.error,
                              ),
                            ),
                          for (final line in state.logs.reversed)
                            Text(line, style: style),
                        ],
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
