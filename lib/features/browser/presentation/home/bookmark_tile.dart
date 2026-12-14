import 'package:flutter/material.dart';

import 'package:aetherlink_browser/aetherlink_browser.dart';
import 'package:aetherlink_flutter/features/browser/application/browser_url_format.dart';
import 'package:aetherlink_flutter/features/browser/presentation/library/bookmarks_tab.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/browser/browser_library.dart';

/// 起始页书签宫格的一格：站点图标（无图标时取首字母）+ 标题，长按删除。
class BookmarkTile extends StatelessWidget {
  const BookmarkTile({
    super.key,
    required this.bookmark,
    required this.onTap,
    required this.onRemove,
  });

  final BrowserBookmark bookmark;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final host = browserRawHostOf(bookmark.url);
    final name = host.replaceFirst(RegExp(r'^www\.'), '');
    final letter = name.isEmpty ? '?' : name.characters.first.toUpperCase();
    final icon = HeadlessBrowserSession.iconFor(bookmark.url);
    return SizedBox(
      width: 72,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        onLongPress: () =>
            confirmRemoveBookmark(context, bookmark.title, onRemove),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            children: [
              CircleAvatar(
                radius: 22,
                backgroundColor: cs.primaryContainer,
                foregroundImage: icon == null ? null : MemoryImage(icon),
                child: Text(
                  letter,
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: cs.onPrimaryContainer,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                bookmark.title.isEmpty ? host : bookmark.title,
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
