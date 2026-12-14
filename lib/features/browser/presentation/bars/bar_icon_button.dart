import 'package:flutter/material.dart';

import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';

/// 栏上的线性图标按钮，不带文字。[onTap] 为 null 时置灰。
class BarIconButton extends StatelessWidget {
  const BarIconButton({
    super.key,
    required this.tooltip,
    this.icon,
    this.child,
    this.onTap,
    this.size = BrowserMetrics.iconSize,
    this.extent = 48,
  });

  final String tooltip;
  final IconData? icon;

  /// 自定义图标内容（如标签数角标），优先于 [icon]。
  final Widget? child;
  final VoidCallback? onTap;
  final double size;
  final double extent;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    return IconButton(
      tooltip: tooltip,
      onPressed: onTap,
      constraints: BoxConstraints.tightFor(width: extent, height: 44),
      padding: EdgeInsets.zero,
      iconSize: size,
      color: p.text,
      disabledColor: p.textMuted,
      icon: child ?? Icon(icon),
    );
  }
}
