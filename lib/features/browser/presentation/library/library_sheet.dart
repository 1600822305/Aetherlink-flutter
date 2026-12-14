import 'package:flutter/material.dart';

import 'package:aetherlink_flutter/features/browser/presentation/dialogs/browser_sheet.dart';
import 'package:aetherlink_flutter/features/browser/presentation/library/bookmarks_tab.dart';
import 'package:aetherlink_flutter/features/browser/presentation/library/downloads_tab.dart';
import 'package:aetherlink_flutter/features/browser/presentation/library/history_tab.dart';
import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';

/// 资料库：书签 / 历史 / 下载三个页签，放在悬浮卡片里。[initialTab] 依次为
/// 0 / 1 / 2。
Future<void> showBrowserLibrarySheet(
  BuildContext context, {
  required ValueChanged<String> onOpen,
  int initialTab = 0,
}) {
  return showBrowserSheet<void>(
    context,
    builder: (sheet) {
      void open(String url) {
        Navigator.pop(sheet);
        onOpen(url);
      }

      final p = BrowserPalette.of(sheet);
      return SizedBox(
        height: MediaQuery.sizeOf(sheet).height * 0.72,
        child: DefaultTabController(
          length: 3,
          initialIndex: initialTab,
          child: Column(
            children: [
              TabBar(
                labelColor: p.text,
                unselectedLabelColor: p.textMuted,
                indicatorColor: p.accent,
                dividerColor: p.line,
                indicatorSize: TabBarIndicatorSize.label,
                tabs: const [
                  Tab(text: '书签'),
                  Tab(text: '历史'),
                  Tab(text: '下载'),
                ],
              ),
              Expanded(
                child: TabBarView(
                  children: [
                    BookmarksTab(onOpen: open),
                    HistoryTab(onOpen: open),
                    const DownloadsTab(),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}
