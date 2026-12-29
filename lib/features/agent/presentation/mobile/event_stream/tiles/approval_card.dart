import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/agent/presentation/mobile/widgets/patch_preview_button.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/agent_approval_registry.dart';
import 'package:aetherlink_flutter/features/agent/application/management_tool_view.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_event.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/event_stream/tiles/event_rail.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/event_stream/tool_detail_sheet.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/widgets/agent_copy_menu.dart';

/// 审批卡（内嵌事件流）：摘要 + 批准/拒绝/更多▾（UI 稿 §五）。
/// 按钮接 [agentApprovalRegistryProvider]：引擎挂起在登记处等裁决；
/// 更多▾ 按本次命中的 pattern 动态生成授权选项（如「总是允许
/// npm run *」），另含整工具宽限/白名单与永久禁止。
/// 无挂起（如重启后的历史卡）时按钮禁用，续跑任务会重新发起审批。
class ApprovalCard extends ConsumerWidget {
  const ApprovalCard({required this.event, required this.taskId, super.key});

  final ToolCallEvent event;
  final String taskId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    const orange = Colors.orange;
    final pending = ref.watch(agentApprovalRegistryProvider)[taskId];
    final management = managementToolView(event);
    final active =
        pending != null &&
        pending.call.name == event.toolName &&
        pending.call.invocation?.eventId == event.id;

    void respond(AgentApprovalDecision decision) {
      ref
          .read(agentApprovalRegistryProvider.notifier)
          .respond(taskId, decision, expected: pending);
    }

    return EventRail(
      node: const Icon(LucideIcons.triangleAlert, size: 14, color: orange),
      child: LongPressCopy(
        title: management?.title ?? event.toolName,
        entries: () => toolCopyEntries(event),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: orange.withValues(alpha: 0.5)),
            color: orange.withValues(alpha: 0.05),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                management == null
                    ? '⚠ 等待授权'
                    : '${management.tool.label} · 等待授权',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: orange,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                active && pending.summary != null
                    ? pending.summary!
                    : management?.approvalSummary ??
                          '${event.toolName} ${event.argSummary}',
                style: theme.textTheme.bodySmall?.copyWith(
                  fontFamily: 'monospace',
                ),
              ),
              if (event.toolName == 'apply_patch')
                PatchPreviewButton(
                  args: active ? pending.call.argsJson : event.argsDetail ?? '',
                ),
              if (management?.tool == ManagementTool.skill)
                TextButton.icon(
                  onPressed: () =>
                      showToolDetailSheet(context, event, taskId: taskId),
                  icon: const Icon(LucideIcons.fileText, size: 15),
                  label: const Text('查看技能参数'),
                ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilledButton(
                    onPressed: active
                        ? () => respond(
                            const AgentApprovalDecision(approved: true),
                          )
                        : null,
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    child: const Text('批准'),
                  ),
                  OutlinedButton(
                    onPressed: active
                        ? () => respond(
                            const AgentApprovalDecision(
                              approved: false,
                              reason: '用户拒绝',
                            ),
                          )
                        : null,
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    child: const Text('拒绝'),
                  ),
                  ApprovalGrantMenuButton(
                    enabled: active,
                    isScoped: active && pending.grantPattern != null,
                    patterns: active ? pending.alwaysPatterns : const [],
                    onSelected: respond,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 「更多 ▾」授权菜单：按本次命中的 pattern 动态生成选项（焦点 tab 复用）。
class ApprovalGrantMenuButton extends StatelessWidget {
  const ApprovalGrantMenuButton({
    super.key,
    required this.enabled,
    this.isScoped = false,
    required this.patterns,
    required this.onSelected,
  });

  final bool enabled;
  final bool isScoped;
  final List<String> patterns;
  final void Function(AgentApprovalDecision decision) onSelected;

  @override
  Widget build(BuildContext context) {
    final label = patterns.join('、');
    return PopupMenuButton<AgentApprovalDecision>(
      popUpAnimationStyle: AnimationStyle.noAnimation,
      enabled: enabled,
      onSelected: onSelected,
      itemBuilder: (context) => [
        if (patterns.isNotEmpty) ...[
          PopupMenuItem(
            value: const AgentApprovalDecision(
              approved: true,
              scope: AgentApprovalScope.taskPatterns,
            ),
            child: Text('批准，本任务允许 $label'),
          ),
          PopupMenuItem(
            value: const AgentApprovalDecision(
              approved: true,
              scope: AgentApprovalScope.alwaysPatterns,
            ),
            child: Text('批准，总是允许 $label'),
          ),
        ],
        PopupMenuItem(
          value: const AgentApprovalDecision(
            approved: true,
            scope: AgentApprovalScope.taskTool,
          ),
          child: Text(isScoped ? '批准，本任务内相同操作不再询问' : '批准，本任务内此工具不再询问'),
        ),
        PopupMenuItem(
          value: const AgentApprovalDecision(
            approved: true,
            scope: AgentApprovalScope.whitelist,
          ),
          child: Text(isScoped ? '批准，总是允许相同操作' : '批准，永久加入白名单'),
        ),
        PopupMenuItem(
          value: const AgentApprovalDecision(
            approved: false,
            reason: '用户拒绝并永久禁止',
            scope: AgentApprovalScope.denyPatterns,
          ),
          child: Text(
            isScoped
                ? '拒绝，总是禁止相同操作'
                : patterns.isEmpty
                ? '拒绝，总是禁止此工具'
                : '拒绝，总是禁止 $label',
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        child: Text(
          '更多 ▾',
          style: Theme.of(context).textTheme.labelLarge?.copyWith(
            color: enabled
                ? Theme.of(context).colorScheme.primary
                : Theme.of(context).disabledColor,
          ),
        ),
      ),
    );
  }
}
