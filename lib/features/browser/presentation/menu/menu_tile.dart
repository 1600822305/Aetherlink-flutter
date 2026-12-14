import 'package:flutter/material.dart';

import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';

/// 菜单宫格的一格：线性图标 + 文字，不带底色（同小米菜单）。
/// [onTap] 为 null 时置灰；[isOn] 表示开关类功能已开启，图标变蓝。
class MenuTile extends StatelessWidget {
  const MenuTile({
    super.key,
    required this.icon,
    required this.label,
    this.onTap,
    this.isOn = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool isOn;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    final enabled = onTap != null;
    final color = !enabled
        ? p.textMuted
        : isOn
        ? p.accent
        : p.text;
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: BrowserMetrics.iconSize, color: color),
            const SizedBox(height: 7),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                color: enabled ? p.text : p.textMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
