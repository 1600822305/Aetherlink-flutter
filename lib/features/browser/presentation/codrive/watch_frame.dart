import 'package:flutter/material.dart';

import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';

/// 旁观时网页四周的淡橙描边：一眼看出这一页是智能体在动。不拦截触摸。
class WatchFrame extends StatelessWidget {
  const WatchFrame({super.key});

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    return IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border.all(color: p.agent.withValues(alpha: 0.5), width: 2.5),
        ),
      ),
    );
  }
}
