import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/agent/presentation/mobile/widgets/agent_response_markdown.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/widgets/agent_html_preview_button.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/loop/finish_result_streamer.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_event.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/event_stream/tiles/event_rail.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/widgets/agent_copy_menu.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/agent_live_text.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/agent_tool_stream.dart';

/// attempt_completion 完成卡片（对标 Roo completion_result）：任务的唯一
/// 完成标记。结果正文在卡片里边生成边显示，头部「任务完成 · N 轮」，
/// 取代原来的正文 + 「任务完成」状态行两段式，避免看起来重复。
/// 被拒（缺 result / stop hook 拦下）时退化成一行弱化提示（仍挂在时间线上）。
/// 正常完成/提交中的卡片是最终交付物，不挂时间线左轨，占满整行宽度。
class CompletionCard extends ConsumerWidget {
  const CompletionCard({required this.event, required this.taskId, super.key});

  final ToolCallEvent event;
  final String taskId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final muted = cs.onSurface.withValues(alpha: 0.5);
    final running = event.state == AgentToolCallState.running;
    final ok = event.state == AgentToolCallState.success;
    // 生成中从工具参数实时通道取（比落库快照新）。
    final liveArgs = running
        ? ref.watch(
            agentToolStreamProvider.select((m) => m[event.id]?.argsText),
          )
        : null;
    final stored = completionResultOf(event);
    final result = running
        ? liveOrStored(
            liveArgs == null
                ? null
                : extractPartialStringField(liveArgs, 'result')?.trim(),
            stored,
            streaming: true,
          )
        : stored;
    // 参数已流完 = 结果已定稿：立即按完成显示，引擎收尾（落库 / stop hook /
    // 状态迁移）在后台进行，不再停在「正在提交结果…」。
    final settled =
        running && completionArgsFinal(liveArgs ?? event.argsDetail);
    final generating = running && !settled;

    if (!running && !ok) {
      return EventRail(
        node: Icon(LucideIcons.circleX, size: 12, color: muted),
        child: LongPressCopy(
          entries: () => [
            CopyEntry(
              '原因',
              event.resultSummary.isNotEmpty ? event.resultSummary : '完成未通过',
            ),
          ],
          child: Text(
            event.resultSummary.isNotEmpty ? event.resultSummary : '完成未通过',
            style: theme.textTheme.labelSmall?.copyWith(color: muted),
          ),
        ),
      );
    }

    final accent = Colors.green.shade600;
    final title = generating
        ? '正在生成结果…'
        : '任务完成${ok && event.resultSummary.isNotEmpty ? ' · ${event.resultSummary}' : ''}';
    final style = theme.textTheme.bodyMedium?.copyWith(height: 1.5);
    final canCopy = !generating && result.isNotEmpty;
    List<CopyEntry> resultEntries() => [CopyEntry('结果', result)];

    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 12),
      child: Container(
        width: double.infinity,
        padding: EdgeInsets.fromLTRB(12, canCopy ? 2 : 10, 12, 12),
        decoration: BoxDecoration(
          color: accent.withValues(alpha: 0.06),
          border: Border.all(color: accent.withValues(alpha: 0.35)),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: LongPressCopy(
                    entries: resultEntries,
                    child: Row(
                      children: [
                        Icon(LucideIcons.circleCheck, size: 14, color: accent),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            title,
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: accent,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (canCopy)
                  Tooltip(
                    message: '复制完整结果',
                    child: TextButton.icon(
                      onPressed: () => showCopyMenu(context, resultEntries()),
                      style: TextButton.styleFrom(
                        foregroundColor: cs.onSurfaceVariant,
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        textStyle: theme.textTheme.labelMedium,
                      ),
                      icon: const Icon(LucideIcons.copy, size: 15),
                      label: const Text('复制'),
                    ),
                  ),
              ],
            ),
            if (result.isNotEmpty || generating) ...[
              if (!canCopy) const SizedBox(height: 6),
              AgentResponseMarkdown(
                content: result,
                style: style,
                isStreaming: generating,
              ),
            ],
            if (ok) CompletedHtmlPreviews(taskId: taskId, eventId: event.id),
          ],
        ),
      ),
    );
  }
}
