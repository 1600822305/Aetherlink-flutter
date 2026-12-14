import 'package:flutter/material.dart';

/// 资料库列表为空时的居中提示。
class BrowserEmptyHint extends StatelessWidget {
  const BrowserEmptyHint(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Text(
        text,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
