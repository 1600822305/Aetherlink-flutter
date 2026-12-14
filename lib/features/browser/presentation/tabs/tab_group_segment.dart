import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/presentation/bars/tab_count_badge.dart';
import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';

/// 多窗口顶部分段：「我的」（标签数方框）/「智能体」（机器人，运行中带橙点）。
/// 对应小米的「普通 / 无痕」分段。
class TabGroupSegment extends StatelessWidget {
  const TabGroupSegment({
    super.key,
    required this.showAgent,
    required this.mineCount,
    required this.hasActiveAgent,
    required this.onChanged,
  });

  final bool showAgent;
  final int mineCount;
  final bool hasActiveAgent;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: p.fillStrong,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _Segment(
            tooltip: '我的标签',
            isSelected: !showAgent,
            onTap: () => onChanged(false),
            child: TabCountBadge(count: mineCount),
          ),
          _Segment(
            tooltip: '智能体标签',
            isSelected: showAgent,
            onTap: () => onChanged(true),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                const Icon(LucideIcons.bot, size: 19),
                if (hasActiveAgent)
                  Positioned(
                    top: -2,
                    right: -4,
                    child: Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: p.agent,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Segment extends StatelessWidget {
  const _Segment({
    required this.tooltip,
    required this.isSelected,
    required this.onTap,
    required this.child,
  });

  final String tooltip;
  final bool isSelected;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    return Tooltip(
      message: tooltip,
      child: Material(
        color: isSelected ? p.card : Colors.transparent,
        borderRadius: BorderRadius.circular(11),
        child: InkWell(
          borderRadius: BorderRadius.circular(11),
          onTap: onTap,
          child: SizedBox(
            width: 64,
            height: 34,
            child: Center(
              child: IconTheme.merge(
                data: IconThemeData(
                  color: isSelected ? p.text : p.textSecondary,
                ),
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
