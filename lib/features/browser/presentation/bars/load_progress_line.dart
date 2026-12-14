import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';

/// 顶栏底部 2px 的加载进度线。加载完成（1）或没有会话时不占位。
class LoadProgressLine extends StatelessWidget {
  const LoadProgressLine({
    super.key,
    required this.progress,
    required this.isActive,
  });

  final ValueListenable<double> progress;
  final bool isActive;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    return ValueListenableBuilder<double>(
      valueListenable: progress,
      builder: (context, value, _) => !isActive || value >= 1
          ? const SizedBox(height: 2)
          : LinearProgressIndicator(
              value: value <= 0 ? null : value,
              minHeight: 2,
              color: p.accent,
              backgroundColor: Colors.transparent,
            ),
    );
  }
}
