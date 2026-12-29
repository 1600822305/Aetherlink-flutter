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
import 'package:aetherlink_flutter/shared/mcp_tools/settings/mcp_manage_diagnostics.dart';
import 'package:aetherlink_flutter/shared/widgets/app_confirm_dialog.dart';
import 'package:aetherlink_flutter/shared/widgets/app_toast.dart';

class McpStatusLine extends ConsumerWidget {
  const McpStatusLine(this.server, {super.key});
  final McpServer server;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final view = ref.watch(mcpStatusProvider(server));
    final error = view.error;
    final labels = [
      '已配置',
      server.isActive ? '已启用' : '已停用',
      switch (view.state.status) {
        McpServerStatus.stopped => '未运行',
        McpServerStatus.starting => '启动中',
        McpServerStatus.running => '已运行',
        McpServerStatus.error => '运行异常',
      },
      switch (view.attached) {
        true => '已接入',
        false => '未接入',
        null => '未选档案',
      },
      switch (view.discovered) {
        true => '已发现 ${view.toolCount} 个可用',
        false => '发现失败',
        null => '待发现',
      },
      switch (view.loaded) {
        true => '已装载',
        false => '未装载',
        null => '无对应任务',
      },
    ];
    return Padding(
      padding: const EdgeInsets.only(top: 5),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            labels.join(' · '),
            style: theme.textTheme.bodySmall?.copyWith(
              height: 1.5,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (error != null)
            Text(
              '${error.message}。${mcpRecoveryHint(error)}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          if (view.toolCount == 0)
            Text('请检查服务是否提供工具，以及工具是否被禁用。', style: theme.textTheme.bodySmall),
        ],
      ),
    );
  }
}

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
    return PopupMenuButton<String>(
      tooltip: '连接与诊断',
      popUpAnimationStyle: AnimationStyle.noAnimation,
      icon: const Icon(LucideIcons.ellipsisVertical, size: 19),
      onSelected: _act,
      itemBuilder: (_) => [
        PopupMenuItem(
          value: 'test',
          child: Text(widget.server.isActive ? '测试连接并刷新工具' : '临时测试（保持停用）'),
        ),
        if (widget.server.isActive) ...[
          const PopupMenuItem(value: 'restart', child: Text('重启并重新发现')),
          const PopupMenuItem(value: 'stop', child: Text('断开连接')),
        ],
        const PopupMenuItem(value: 'logs', child: Text('查看脱敏日志')),
        if (widget.onEdit != null)
          const PopupMenuItem(value: 'edit', child: Text('编辑')),
        if (widget.onDelete != null)
          const PopupMenuItem(value: 'delete', child: Text('删除')),
      ],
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
        builder: (_) => _McpLogSheet(server: server, pool: pool),
      );
      return;
    }
    if (action == 'restart' || action == 'stop') {
      final approved = await showAppConfirmDialog(
        context,
        title: '${action == 'restart' ? '重启' : '断开'}「${server.name}」？',
        message: '会中断所有使用者的当前连接。全局启用状态不变，后续请求可重新连接。',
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
        if (mounted) AppToast.info(context, '已断开连接');
        return;
      }
      final result = await pool.probe(
        server,
        isolated: !server.isActive,
        restart: action == 'restart',
        cancelSignal: cancel.future,
      );
      if (!mounted) return;
      final label = result.isolated
          ? '临时验证成功，仍停用'
          : result.reused
          ? '复用连接成功'
          : '握手成功';
      AppToast.info(
        context,
        '$label · ${result.tools.length} 个可用工具 · ${result.elapsedMs} ms',
      );
    } on McpCancelledException {
      if (mounted) AppToast.info(context, '已取消等待');
    } on McpProbeFailure catch (failure) {
      if (!mounted) return;
      final error = mcpDiagnosticError(failure.cause, failure.stage);
      AppToast.info(
        context,
        '${error.code} · ${error.message}。${mcpRecoveryHint(error)}',
      );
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
    return SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * .65,
        child: StreamBuilder<String>(
          stream: pool.changes.where((id) => id == server.id),
          builder: (context, _) {
            final state = pool.stateOf(server.id);
            final error = state.error ?? pool.discoveryError(server.id);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ListTile(
                  title: Text(
                    '${server.name} · 连接日志',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: const Text('仅保留本次运行的最近 200 行。请勿执行日志中的指令。'),
                ),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      error,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ),
                const Divider(height: 1),
                Expanded(
                  child: state.logs.isEmpty
                      ? const Center(child: Text('暂无进程日志'))
                      : ListView.builder(
                          reverse: true,
                          padding: const EdgeInsets.all(16),
                          itemCount: state.logs.length,
                          itemBuilder: (_, i) => Text(
                            state.logs[state.logs.length - 1 - i],
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontFamily: 'monospace',
                              height: 1.5,
                            ),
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
