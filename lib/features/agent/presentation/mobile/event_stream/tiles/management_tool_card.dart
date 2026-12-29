import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/agent/application/management_tool_view.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_event.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/event_stream/tiles/event_rail.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/event_stream/tool_detail_sheet.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/widgets/agent_copy_menu.dart';

extension ManagementToolIcon on ManagementTool {
  IconData get icon => switch (this) {
    ManagementTool.mcp => LucideIcons.server,
    ManagementTool.skill => LucideIcons.bookOpen,
  };
}

class ManagementToolCard extends StatelessWidget {
  const ManagementToolCard({
    required this.event,
    required this.taskId,
    this.inWorkbench = false,
    super.key,
  });

  final ToolCallEvent event;
  final String taskId;
  final bool inWorkbench;

  static const _kPreviewLimit = 3;

  @override
  Widget build(BuildContext context) {
    final view = managementToolView(event)!;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final accent = view.tool == ManagementTool.mcp ? cs.primary : cs.tertiary;
    final muted = cs.onSurfaceVariant;
    final warning = theme.brightness == Brightness.dark
        ? Colors.amber.shade300
        : Colors.orange.shade900;
    final (icon, color) = switch (view.state) {
      AgentToolCallState.running => (LucideIcons.loaderCircle, accent),
      AgentToolCallState.waitingApproval => (LucideIcons.circleAlert, warning),
      AgentToolCallState.denied => (LucideIcons.ban, muted),
      AgentToolCallState.failure => (LucideIcons.circleX, cs.error),
      AgentToolCallState.success when view.warning != null => (
        LucideIcons.triangleAlert,
        warning,
      ),
      AgentToolCallState.success => (
        LucideIcons.circleCheck,
        theme.brightness == Brightness.dark
            ? Colors.green.shade300
            : Colors.green.shade800,
      ),
    };
    final running = view.state == AgentToolCallState.running;
    final node = running
        ? SizedBox.square(
            dimension: 14,
            child: CircularProgressIndicator(strokeWidth: 2, color: color),
          )
        : Icon(icon, size: 15, color: color);
    final elapsed = event.elapsed;
    CopyEntry summaryEntry() => CopyEntry('摘要', view.summary);
    final card = Material(
      color: cs.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: view.warning == null
              ? cs.outlineVariant
              : color.withValues(alpha: .45),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => showToolDetailSheet(context, event, taskId: taskId),
        onLongPress: () => showCopyMenu(context, [
          summaryEntry(),
          ...toolCopyEntries(event),
        ], title: view.title),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(view.tool.icon, size: 16, color: accent),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      view.title,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: accent,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  if (inWorkbench) ...[node, const SizedBox(width: 4)],
                  Text(
                    view.status,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: color,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              if (view.target case final target?) ...[
                const SizedBox(height: 6),
                Text(
                  target,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              if (view.facts.isNotEmpty) ...[
                const SizedBox(height: 6),
                Wrap(
                  spacing: 5,
                  runSpacing: 5,
                  children: [
                    for (final fact in view.facts)
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: cs.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          child: Text(
                            fact,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: muted,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
              if (view.warning case final problem?) ...[
                const SizedBox(height: 6),
                Text(
                  problem,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(color: color),
                ),
              ],
              if (view.description case final description?) ...[
                const SizedBox(height: 5),
                Text(
                  description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(color: muted),
                ),
              ],
              if (view.items.isNotEmpty) ...[
                const Divider(height: 16),
                for (final item in view.items.take(
                  inWorkbench ? view.items.length : _kPreviewLimit,
                ))
                  _ManagementRow(item, full: inWorkbench),
              ],
              Row(
                children: [
                  Expanded(
                    child: !inWorkbench && view.items.length > _kPreviewLimit
                        ? Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton(
                              style: TextButton.styleFrom(
                                padding: EdgeInsets.zero,
                                visualDensity: VisualDensity.compact,
                              ),
                              onPressed: () => _showList(context, view),
                              child: Text(
                                '查看全部 ${view.items.length} 项',
                                style: theme.textTheme.labelMedium,
                              ),
                            ),
                          )
                        : Text(
                            elapsed == null ? '' : _duration(elapsed),
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: muted,
                            ),
                          ),
                  ),
                  IconButton(
                    tooltip: '复制摘要',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(LucideIcons.copy, size: 15, color: muted),
                    onPressed: () => showCopyMenu(context, [summaryEntry()]),
                  ),
                  Text(
                    '详情',
                    style: theme.textTheme.labelMedium?.copyWith(color: muted),
                  ),
                  Icon(LucideIcons.chevronRight, size: 14, color: muted),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    return inWorkbench ? card : EventRail(node: node, child: card);
  }

  String _duration(Duration d) => d.inMilliseconds < 1000
      ? '${d.inMilliseconds} ms'
      : '${(d.inMilliseconds / 1000).toStringAsFixed(1)} s';

  Future<void> _showList(BuildContext context, ManagementToolView view) {
    FocusManager.instance.primaryFocus?.unfocus();
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * .65,
          child: Column(
            children: [
              ListTile(
                leading: Icon(view.tool.icon),
                title: Text(view.title),
                subtitle: view.target == null
                    ? null
                    : Text(
                        view.target!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
              ),
              const Divider(height: 1),
              Expanded(
                child: ListView.separated(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  itemCount: view.items.length,
                  separatorBuilder: (_, _) => const Divider(height: 14),
                  itemBuilder: (_, index) =>
                      _ManagementRow(view.items[index], full: true),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ManagementRow extends StatelessWidget {
  const _ManagementRow(this.item, {this.full = false});
  final ManagementItem item;
  final bool full;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final name = Text(
      item.name,
      style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600),
      maxLines: full ? null : 1,
      overflow: full ? null : TextOverflow.ellipsis,
    );
    final detail = Text(
      item.detail,
      style: theme.textTheme.labelSmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
      maxLines: full ? null : 1,
      overflow: full ? null : TextOverflow.ellipsis,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: full
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [name, if (item.detail.isNotEmpty) detail],
            )
          : Row(
              children: [
                Expanded(child: name),
                if (item.detail.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Flexible(flex: 2, child: detail),
                ],
              ],
            ),
    );
  }
}
