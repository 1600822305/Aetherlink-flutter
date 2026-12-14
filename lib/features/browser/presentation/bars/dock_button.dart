import 'package:flutter/material.dart';

/// 手机底部工具条上的按钮。[onTap] 为 null 时置灰。
class DockButton extends StatelessWidget {
  const DockButton({
    super.key,
    required this.tooltip,
    this.icon,
    this.child,
    this.onTap,
  });

  final String tooltip;
  final IconData? icon;

  /// 自定义图标内容（如标签数角标），优先于 [icon]。
  final Widget? child;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return IconButton(
      tooltip: tooltip,
      onPressed: onTap,
      constraints: const BoxConstraints.tightFor(width: 42, height: 48),
      padding: EdgeInsets.zero,
      iconSize: 20,
      color: cs.onSurface,
      disabledColor: cs.onSurface.withValues(alpha: 0.28),
      icon: child ?? Icon(icon),
    );
  }
}
