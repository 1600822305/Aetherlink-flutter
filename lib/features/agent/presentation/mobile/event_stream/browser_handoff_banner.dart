import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/app/di/agent_browser_access.dart';
import 'package:aetherlink_flutter/app/router/app_router.dart';

/// 与内置浏览器里标识智能体的橙色一致，用户一眼能对上是同一件事。
const Color _kAgentOrange = Color(0xFFFF6900);

/// 话题页输入区上方的交接横幅：智能体在浏览器里请你接手（登录、验证码…）
/// 时出现，「去处理」直接打开那个标签；你在浏览器里点「交回」后它自动
/// 消失，智能体会被叫醒继续。
class BrowserHandoffBanner extends ConsumerWidget {
  const BrowserHandoffBanner({super.key, required this.taskId});

  final String taskId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final handoffs = ref.watch(
      agentBrowserHandoffsProvider.select(
        (all) => [
          for (final h in all)
            if (h.taskId == taskId) h,
        ],
      ),
    );
    if (handoffs.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
      child: Column(
        children: [for (final h in handoffs) _HandoffCard(handoff: h)],
      ),
    );
  }
}

class _HandoffCard extends StatelessWidget {
  const _HandoffCard({required this.handoff});

  final AgentBrowserHandoff handoff;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final note = handoff.note;
    return Container(
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      decoration: BoxDecoration(
        color: _kAgentOrange.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _kAgentOrange.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: const BoxDecoration(
              color: _kAgentOrange,
              shape: BoxShape.circle,
            ),
            child: const Icon(LucideIcons.hand, size: 16, color: Colors.white),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  note == null || note.isEmpty ? '智能体请你在浏览器里接手' : note,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: cs.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '「${handoff.title}」· 处理完点交回，它会自动继续',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: cs.onSurface.withValues(alpha: 0.6),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(
            style: FilledButton.styleFrom(
              shape: const StadiumBorder(),
              visualDensity: VisualDensity.compact,
            ),
            onPressed: () => context.push(
              AppRouter.browserCoDrivePath,
              extra: BrowserSessionTarget(handoff.sessionId),
            ),
            child: const Text('去处理'),
          ),
        ],
      ),
    );
  }
}
