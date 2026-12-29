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
        : Icon(
            icon,
            size: 15,
            color: color,
            semanticLabel: view.state == AgentToolCallState.success
                ? view.status
                : null,
          );
    final hasWarning = view.warning != null;
    final previewColor = hasWarning ? color : muted;
    final card = Material(
      color: cs.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(
          color: hasWarning
              ? color.withValues(alpha: .36)
              : cs.outlineVariant.withValues(alpha: .55),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openDetails(context, view),
        onLongPress: () => showCopyMenu(context, [
          CopyEntry('摘要', view.summary),
          ...toolCopyEntries(event),
        ], title: view.title),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: Row(
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: .10),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: SizedBox.square(
                  dimension: 32,
                  child: Icon(
                    view.tool.icon,
                    size: 17,
                    color: accent,
                    semanticLabel: view.tool.label,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text.rich(
                      TextSpan(
                        text: view.compactTitle,
                        children: [
                          if (view.target case final target?)
                            TextSpan(
                              text: ' · $target',
                              style: const TextStyle(
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                        ],
                      ),
                      style: theme.textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 3),
                    Text(
                      view.preview,
                      maxLines: hasWarning ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: previewColor,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              if (inWorkbench) ...[node, const SizedBox(width: 4)],
              Icon(LucideIcons.chevronRight, size: 15, color: muted),
            ],
          ),
        ),
      ),
    );
    return inWorkbench ? card : EventRail(node: node, child: card);
  }

  Future<void> _openDetails(
    BuildContext context,
    ManagementToolView view,
  ) async {
    if (view.state == AgentToolCallState.running ||
        view.state == AgentToolCallState.waitingApproval) {
      return showToolDetailSheet(context, event, taskId: taskId);
    }
    FocusManager.instance.primaryFocus?.unfocus();
    final showRaw = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (context) {
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * .72,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    itemCount: view.items.length + 1,
                    itemBuilder: (_, index) {
                      if (index == 0) return _detailHeader(context, view);
                      final item = view.items[index - 1];
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: Text(item.name),
                        subtitle: item.detail.isEmpty
                            ? null
                            : Text(item.detail),
                      );
                    },
                  ),
                ),
                const Divider(height: 1),
                Wrap(
                  spacing: 12,
                  children: [
                    TextButton.icon(
                      onPressed: () => showCopyMenu(context, [
                        CopyEntry('摘要', view.summary),
                      ]),
                      icon: const Icon(LucideIcons.copy, size: 15),
                      label: const Text('复制摘要'),
                    ),
                    TextButton.icon(
                      onPressed: () => Navigator.of(context).pop(true),
                      icon: const Icon(LucideIcons.braces, size: 15),
                      label: const Text('参数与输出'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
    if (showRaw == true && context.mounted) {
      await showToolDetailSheet(context, event, taskId: taskId);
    }
  }

  Widget _detailHeader(BuildContext context, ManagementToolView view) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(view.title, style: theme.textTheme.titleMedium),
        const SizedBox(height: 6),
        Text(
          [?view.target, view.status].join(' · '),
          style: theme.textTheme.bodyMedium,
        ),
        if (view.facts.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            view.facts.join(' · '),
            style: theme.textTheme.bodySmall?.copyWith(
              color: cs.onSurfaceVariant,
            ),
          ),
        ],
        if (view.warning case final message?) ...[
          const SizedBox(height: 8),
          Text(
            message,
            style: theme.textTheme.bodyMedium?.copyWith(color: cs.error),
          ),
        ],
        if (view.description case final description?) ...[
          const SizedBox(height: 6),
          Text(description, style: theme.textTheme.bodySmall),
        ],
        const SizedBox(height: 12),
      ],
    );
  }
}
