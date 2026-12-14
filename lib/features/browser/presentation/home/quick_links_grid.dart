import 'package:aetherlink_browser/aetherlink_browser.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_url_format.dart';
import 'package:aetherlink_flutter/features/browser/presentation/library/bookmarks_tab.dart';
import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/browser/browser_library.dart';

/// 首页快捷网址：取前 10 个书签，五列圆角方块。长按删除。
class QuickLinksGrid extends StatelessWidget {
  const QuickLinksGrid({super.key, required this.onOpen});

  static const int _kMax = 10;

  final ValueChanged<String> onOpen;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    final library = BrowserLibrary.instance;
    final bookmarks = library.bookmarks.take(_kMax).toList();
    if (bookmarks.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 18),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(LucideIcons.star, size: 14, color: p.textMuted),
            const SizedBox(width: 6),
            Text(
              '在网页里点 ☆ 收藏，常用网址会出现在这里',
              style: TextStyle(fontSize: 12, color: p.textMuted),
            ),
          ],
        ),
      );
    }
    return GridView.count(
      crossAxisCount: 5,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: 14,
      crossAxisSpacing: 4,
      childAspectRatio: 0.82,
      padding: const EdgeInsets.symmetric(vertical: 22),
      children: [
        for (final b in bookmarks)
          QuickLinkTile(
            bookmark: b,
            onTap: () => onOpen(b.url),
            onRemove: () => library.removeBookmark(b.url),
          ),
      ],
    );
  }
}

class QuickLinkTile extends StatelessWidget {
  const QuickLinkTile({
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
    final p = BrowserPalette.of(context);
    final host = browserHostOf(bookmark.url);
    final letter = host.isEmpty ? '?' : host.characters.first.toUpperCase();
    final icon = HeadlessBrowserSession.iconFor(bookmark.url);
    final label = bookmark.title.isEmpty ? host : bookmark.title;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      onLongPress: () => confirmRemoveBookmark(context, label, onRemove),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 42,
            height: 42,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: p.fill,
              borderRadius: BorderRadius.circular(13),
            ),
            clipBehavior: Clip.antiAlias,
            child: icon != null
                ? Image.memory(
                    icon,
                    width: 24,
                    height: 24,
                    gaplessPlayback: true,
                  )
                : Text(
                    letter,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: p.text,
                    ),
                  ),
          ),
          const SizedBox(height: 6),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11, color: p.textSecondary),
          ),
        ],
      ),
    );
  }
}
