import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/presentation/home/bookmark_tile.dart';
import 'package:aetherlink_flutter/features/browser/presentation/library/history_tile.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/browser/browser_library.dart';

/// 新标签起始页：搜索入口、资料库快捷入口、书签宫格 + 最近访问。
class BrowserStartPage extends StatelessWidget {
  const BrowserStartPage({
    super.key,
    required this.onOpen,
    required this.onSearch,
    required this.onLibrary,
    required this.engine,
  });

  final ValueChanged<String> onOpen;
  final VoidCallback onSearch;
  final ValueChanged<int> onLibrary;
  final String engine;

  @override
  Widget build(BuildContext context) {
    final library = BrowserLibrary.instance;
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    return ListenableBuilder(
      listenable: library,
      builder: (context, _) {
        final bookmarks = library.bookmarks;
        final recent = library.history.take(8).toList();
        final empty = bookmarks.isEmpty && recent.isEmpty;
        return DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: const Alignment(0, -1),
              radius: 1.15,
              colors: [
                theme.colorScheme.primaryContainer.withValues(alpha: 0.46),
                theme.colorScheme.surface,
              ],
            ),
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
                children: [
                  SizedBox(height: empty ? 64 : 8),
                  const _Logo(),
                  const SizedBox(height: 12),
                  Text(
                    'AetherLink',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 22),
                  Material(
                    color: theme.colorScheme.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(28),
                    child: ListTile(
                      shape: const StadiumBorder(),
                      leading: const Icon(LucideIcons.search, size: 20),
                      title: Text(
                        '用$engine搜索或输入网址',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: muted,
                        ),
                      ),
                      onTap: onSearch,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 8,
                    children: [
                      for (final (tab, icon, label) in [
                        (0, LucideIcons.bookMarked, '书签'),
                        (1, LucideIcons.history, '历史'),
                        (2, LucideIcons.download, '下载'),
                      ])
                        TextButton.icon(
                          onPressed: () => onLibrary(tab),
                          icon: Icon(icon, size: 16),
                          label: Text(label),
                        ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  if (empty)
                    Text(
                      '在「更多」中收藏网页，常用书签和最近访问会显示在这里。',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(color: muted),
                    ),
                  if (bookmarks.isNotEmpty) ...[
                    const _Heading('书签'),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        for (final b in bookmarks.take(16))
                          BookmarkTile(
                            bookmark: b,
                            onTap: () => onOpen(b.url),
                            onRemove: () => library.removeBookmark(b.url),
                          ),
                      ],
                    ),
                    const SizedBox(height: 20),
                  ],
                  if (recent.isNotEmpty) ...[
                    const _Heading('最近访问'),
                    for (final h in recent)
                      HistoryTile(
                        entry: h,
                        onTap: () => onOpen(h.url),
                        onRemove: () => library.removeHistory(h.url),
                      ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _Logo extends StatelessWidget {
  const _Logo();

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: cs.surface,
          shape: BoxShape.circle,
          border: Border.all(color: cs.primary.withValues(alpha: 0.14)),
        ),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Icon(LucideIcons.orbit, size: 40, color: cs.primary),
        ),
      ),
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      text,
      style: theme.textTheme.labelMedium?.copyWith(
        fontWeight: FontWeight.w700,
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
  }
}
