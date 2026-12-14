import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/presentation/dialogs/browser_confirm_dialog.dart';
import 'package:aetherlink_flutter/features/browser/presentation/library/empty_hint.dart';
import 'package:aetherlink_flutter/features/browser/presentation/library/history_tile.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/browser/browser_library.dart';

/// 资料库 · 历史页。
class HistoryTab extends StatelessWidget {
  const HistoryTab({super.key, required this.onOpen});

  final ValueChanged<String> onOpen;

  @override
  Widget build(BuildContext context) {
    final library = BrowserLibrary.instance;
    return ListenableBuilder(
      listenable: library,
      builder: (context, _) {
        final items = library.history;
        if (items.isEmpty) return const BrowserEmptyHint('没有浏览历史');
        return Column(
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                icon: const Icon(LucideIcons.trash2, size: 16),
                label: const Text('清空历史'),
                onPressed: () async {
                  if (await showBrowserConfirmDialog(
                    context,
                    title: '清空浏览历史',
                    message: '清空全部浏览历史？此操作无法撤销。',
                    confirmLabel: '清空',
                  )) {
                    await library.clearHistory();
                  }
                },
              ),
            ),
            Expanded(
              child: ListView.builder(
                itemCount: items.length,
                itemBuilder: (context, i) => Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: HistoryTile(
                    entry: items[i],
                    onTap: () => onOpen(items[i].url),
                    onRemove: () => library.removeHistory(items[i].url),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
