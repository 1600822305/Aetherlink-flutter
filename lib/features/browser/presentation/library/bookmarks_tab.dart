import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/presentation/dialogs/browser_confirm_dialog.dart';
import 'package:aetherlink_flutter/features/browser/presentation/library/empty_hint.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/browser/browser_library.dart';

/// 删除书签前确认。首页快捷网址的长按删除也走这里。
Future<void> confirmRemoveBookmark(
  BuildContext context,
  String title,
  VoidCallback onRemove,
) async {
  final ok = await showBrowserConfirmDialog(
    context,
    title: '删除书签',
    message: '删除「$title」？',
    confirmLabel: '删除',
  );
  if (ok) onRemove();
}

/// 资料库 · 书签页。
class BookmarksTab extends StatelessWidget {
  const BookmarksTab({super.key, required this.onOpen});

  final ValueChanged<String> onOpen;

  @override
  Widget build(BuildContext context) {
    final library = BrowserLibrary.instance;
    return ListenableBuilder(
      listenable: library,
      builder: (context, _) {
        final items = library.bookmarks;
        if (items.isEmpty) return const BrowserEmptyHint('还没有书签');
        return ListView.builder(
          itemCount: items.length,
          itemBuilder: (context, index) {
            final b = items[index];
            return ListTile(
              leading: const Icon(LucideIcons.star, size: 18),
              title: Text(
                b.title.isEmpty ? b.url : b.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                b.url,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: IconButton(
                tooltip: '删除',
                icon: const Icon(LucideIcons.trash2, size: 18),
                onPressed: () => confirmRemoveBookmark(
                  context,
                  b.title.isEmpty ? b.url : b.title,
                  () => library.removeBookmark(b.url),
                ),
              ),
              onTap: () => onOpen(b.url),
            );
          },
        );
      },
    );
  }
}
