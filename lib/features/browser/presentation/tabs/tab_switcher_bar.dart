import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/presentation/bars/bar_icon_button.dart';
import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';

/// 多窗口底栏（小米式）：左 🗑 关闭我的全部标签，中间黑色圆钮 ＋ 新建，
/// 右 ↶ 恢复刚关闭的标签。
class TabSwitcherBar extends StatelessWidget {
  const TabSwitcherBar({
    super.key,
    required this.onCloseAll,
    required this.onNewTab,
    required this.onUndo,
  });

  final VoidCallback? onCloseAll;
  final VoidCallback onNewTab;
  final VoidCallback? onUndo;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    return SafeArea(
      top: false,
      child: SizedBox(
        height: 66,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceAround,
          children: [
            BarIconButton(
              tooltip: '关闭我的全部标签',
              icon: LucideIcons.trash2,
              onTap: onCloseAll,
            ),
            Tooltip(
              message: '新标签',
              child: Material(
                color: p.text,
                shape: const CircleBorder(),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: onNewTab,
                  child: SizedBox(
                    width: 52,
                    height: 52,
                    child: Icon(LucideIcons.plus, size: 26, color: p.card),
                  ),
                ),
              ),
            ),
            BarIconButton(
              tooltip: '恢复刚关闭的标签',
              icon: LucideIcons.undo2,
              onTap: onUndo,
            ),
          ],
        ),
      ),
    );
  }
}
