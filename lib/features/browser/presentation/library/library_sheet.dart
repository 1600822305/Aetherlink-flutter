import 'package:flutter/material.dart';

import 'package:aetherlink_flutter/features/browser/presentation/library/bookmarks_tab.dart';
import 'package:aetherlink_flutter/features/browser/presentation/library/downloads_tab.dart';
import 'package:aetherlink_flutter/features/browser/presentation/library/history_tab.dart';

/// 资料库抽屉：书签 / 历史 / 下载三个页签。[initialTab] 依次为 0 / 1 / 2。
Future<void> showBrowserLibrarySheet(
  BuildContext context, {
  required ValueChanged<String> onOpen,
  int initialTab = 0,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) {
      void open(String url) {
        Navigator.pop(context);
        onOpen(url);
      }

      final cs = Theme.of(context).colorScheme;
      return SizedBox(
        height: MediaQuery.of(context).size.height * 0.75,
        child: DefaultTabController(
          length: 3,
          initialIndex: initialTab,
          child: Column(
            children: [
              TabBar(
                labelColor: cs.onSurface,
                unselectedLabelColor: cs.onSurfaceVariant,
                indicatorColor: cs.primary,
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
