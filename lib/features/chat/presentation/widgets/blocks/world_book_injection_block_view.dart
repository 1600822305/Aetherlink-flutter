import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/chat/domain/entities/message_block.dart';

/// Renders a `WORLD_BOOK_INJECTION` block: a collapsed 「本轮注入 N 条世界书」
/// chip (with the estimated token cost) that expands to the entry names, each
/// with why it fired（命中的关键词 / 常驻 / 持续中 / 递归…）when recorded.
/// Entries dropped by the token budget are counted and listed as well.
/// Styled like [MemoryInjectionBlockView] so the two info blocks read as a set.
class WorldBookInjectionBlockView extends StatefulWidget {
  const WorldBookInjectionBlockView({required this.block, super.key});

  final WorldBookInjectionBlock block;

  @override
  State<WorldBookInjectionBlockView> createState() =>
      _WorldBookInjectionBlockViewState();
}

class _WorldBookInjectionBlockViewState
    extends State<WorldBookInjectionBlockView> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final entries = widget.block.entries;
    final reasons = widget.block.reasons;
    final skipped = widget.block.skipped;
    final items = [
      for (var i = 0; i < entries.length; i++)
        (entries[i], i < reasons.length ? reasons[i] : ''),
      for (final name in skipped) (name, '超出注入上限，未注入'),
    ];
    final hasDetail = items.isNotEmpty;
    final tokens = widget.block.estimatedTokens;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: cs.tertiary.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: cs.tertiary.withValues(alpha: 0.18)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GestureDetector(
            onTap: hasDetail
                ? () => setState(() => _expanded = !_expanded)
                : null,
            behavior: HitTestBehavior.opaque,
            child: Row(
              children: [
                Icon(LucideIcons.bookMarked, size: 15, color: cs.tertiary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '本轮注入 ${widget.block.count} 条世界书'
                    '${tokens > 0 ? ' · 约 $tokens tokens' : ''}'
                    '${skipped.isEmpty ? '' : ' · ${skipped.length} 条超出上限'}',
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: cs.onSurface.withValues(alpha: 0.75),
                    ),
                  ),
                ),
                if (hasDetail)
                  Icon(
                    _expanded ? LucideIcons.chevronUp : LucideIcons.chevronDown,
                    size: 15,
                    color: cs.onSurface.withValues(alpha: 0.4),
                  ),
              ],
            ),
          ),
          if (_expanded && hasDetail) ...[
            Divider(height: 14, color: cs.tertiary.withValues(alpha: 0.15)),
            for (final (i, (name, reason)) in items.indexed) ...[
              if (i > 0) const SizedBox(height: 6),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Icon(
                      LucideIcons.dot,
                      size: 14,
                      color: cs.tertiary.withValues(alpha: 0.7),
                    ),
                  ),
                  const SizedBox(width: 2),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: cs.onSurface.withValues(alpha: 0.8),
                            height: 1.4,
                          ),
                        ),
                        if (reason.isNotEmpty)
                          Text(
                            reason,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: cs.onSurface.withValues(alpha: 0.5),
                              height: 1.35,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
            if (skipped.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                '注入上限可在「设置 → 世界书 → 全局设置」里调高',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: cs.onSurface.withValues(alpha: 0.5),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }
}
