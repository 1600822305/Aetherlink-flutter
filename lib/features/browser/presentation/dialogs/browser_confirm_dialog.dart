import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/presentation/controls/browser_pill_button.dart';
import 'package:aetherlink_flutter/features/browser/presentation/dialogs/browser_sheet.dart';
import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';

/// 小米式确认框：从底部浮起的卡片，警告图标 + 标题 + 说明，灰色取消、
/// 蓝色确认两个胶囊按钮。只在用户点确认时返回 true。
Future<bool> showBrowserConfirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
  String cancelLabel = '取消',
}) async {
  final result = await showBrowserSheet<bool>(
    context,
    showHandle: false,
    builder: (sheet) {
      final p = BrowserPalette.of(sheet);
      return Padding(
        padding: const EdgeInsets.fromLTRB(18, 24, 18, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(LucideIcons.triangleAlert, size: 40, color: p.textMuted),
            const SizedBox(height: 10),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: p.text,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              message,
              style: TextStyle(
                fontSize: 13,
                height: 1.55,
                color: p.textSecondary,
              ),
            ),
            const SizedBox(height: 18),
            Row(
              children: [
                Expanded(
                  child: BrowserPillButton(
                    label: cancelLabel,
                    isPrimary: false,
                    height: 46,
                    expand: true,
                    onPressed: () => Navigator.pop(sheet, false),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: BrowserPillButton(
                    label: confirmLabel,
                    height: 46,
                    expand: true,
                    onPressed: () => Navigator.pop(sheet, true),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    },
  );
  return result ?? false;
}
