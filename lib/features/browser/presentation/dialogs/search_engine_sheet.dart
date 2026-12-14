import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_address_controller.dart';
import 'package:aetherlink_flutter/features/browser/presentation/dialogs/browser_sheet.dart';
import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';

/// 选择默认搜索引擎。返回 null 表示用户取消。
Future<BrowserSearchEngine?> showSearchEngineSheet(
  BuildContext context, {
  required BrowserSearchEngine current,
}) {
  return showBrowserSheet<BrowserSearchEngine>(
    context,
    builder: (sheet) {
      final p = BrowserPalette.of(sheet);
      return ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 12),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: Text(
              '默认搜索引擎',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: p.text,
              ),
            ),
          ),
          for (final engine in BrowserSearchEngine.values)
            ListTile(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
              title: Text(engine.label),
              subtitle: Text(engine.host),
              trailing: engine == current
                  ? Icon(LucideIcons.check, color: p.accent)
                  : null,
              onTap: () => Navigator.pop(sheet, engine),
            ),
        ],
      );
    },
  );
}
