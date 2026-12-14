import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_address_controller.dart';

/// 选择默认搜索引擎。返回 null 表示用户取消。
Future<BrowserSearchEngine?> showSearchEngineSheet(
  BuildContext context, {
  required BrowserSearchEngine current,
}) {
  return showModalBottomSheet<BrowserSearchEngine>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (sheet) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          ListTile(
            title: Text(
              '默认搜索引擎',
              style: Theme.of(
                sheet,
              ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
          for (final engine in BrowserSearchEngine.values)
            ListTile(
              title: Text(engine.label),
              subtitle: Text(engine.host),
              trailing: engine == current
                  ? const Icon(LucideIcons.check)
                  : null,
              onTap: () => Navigator.pop(sheet, engine),
            ),
        ],
      ),
    ),
  );
}
