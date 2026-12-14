import 'package:flutter/material.dart';

/// 智能体标签的 WebView 被回收后的占位说明。
class ReleasedPlaceholder extends StatelessWidget {
  const ReleasedPlaceholder({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Text(
          '这个智能体标签的页面已释放以节省内存，\n智能体下次操作时会自动重新打开。',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}
