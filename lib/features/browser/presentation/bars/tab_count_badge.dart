import 'package:flutter/material.dart';

/// 标签数方框（同 kelivo / 系统浏览器）。超过 99 显示 `:D`。
class TabCountBadge extends StatelessWidget {
  const TabCountBadge({super.key, required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final color =
        IconTheme.of(context).color ?? Theme.of(context).colorScheme.onSurface;
    return Container(
      width: 22,
      height: 22,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        border: Border.all(color: color, width: 1.6),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        count > 99 ? ':D' : '$count',
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: color,
          height: 1,
        ),
      ),
    );
  }
}
