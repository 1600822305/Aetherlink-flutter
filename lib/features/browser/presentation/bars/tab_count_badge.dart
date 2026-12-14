import 'package:flutter/material.dart';

import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';

/// 标签数方框（小米 / 系统浏览器同款）。[hasActiveAgent] 时右上角亮橙点，
/// 提示有智能体标签正在运行。超过 99 显示 `:D`。
class TabCountBadge extends StatelessWidget {
  const TabCountBadge({
    super.key,
    required this.count,
    this.hasActiveAgent = false,
  });

  final int count;
  final bool hasActiveAgent;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    final color = IconTheme.of(context).color ?? p.text;
    return SizedBox(
      width: 26,
      height: 26,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          Container(
            width: 20,
            height: 20,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              border: Border.all(color: color, width: 1.7),
              borderRadius: BorderRadius.circular(5),
            ),
            child: Text(
              count > 99 ? ':D' : '$count',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: color,
                height: 1,
              ),
            ),
          ),
          if (hasActiveAgent)
            Positioned(
              top: 0,
              right: 0,
              child: Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: p.agent,
                  shape: BoxShape.circle,
                  border: Border.all(color: p.card, width: 1.5),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
