import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_view.dart';
import 'package:aetherlink_flutter/features/browser/presentation/pages/browser_chrome.dart';
import 'package:aetherlink_flutter/features/browser/presentation/search/clipboard_link_banner.dart';
import 'package:aetherlink_flutter/features/browser/presentation/search/recent_search_grid.dart';
import 'package:aetherlink_flutter/features/browser/presentation/search/suggestion_tile.dart';
import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';

/// 搜索联想主体：直达/搜索、剪贴板链接、书签与历史联想、最近搜索。
/// 手机搜索页和宽屏地址栏下拉面板共用。
class SearchSuggestions extends StatefulWidget {
  const SearchSuggestions({
    super.key,
    required this.chrome,
    required this.view,
  });

  final BrowserChrome chrome;
  final BrowserView view;

  @override
  State<SearchSuggestions> createState() => _SearchSuggestionsState();
}

class _SearchSuggestionsState extends State<SearchSuggestions> {
  BrowserChrome get _chrome => widget.chrome;

  void _open(String input) => _chrome.go(widget.view.id, input);

  void _fill(String text) => _chrome.address.value = TextEditingValue(
    text: text,
    selection: TextSelection.collapsed(offset: text.length),
  );

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    final search = _chrome.browser.search;
    final currentUrl = widget.view.isHome
        ? null
        : _chrome.browser.tabs.urlOf(widget.view.id);
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _chrome.address,
      builder: (context, value, _) {
        final query = value.text.trim();
        final typed = query.isNotEmpty && query != currentUrl;
        final items = search.suggestions(typed ? query : '');
        return ListView(
          padding: const EdgeInsets.only(bottom: 16),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          children: [
            if (widget.view.isWatching)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Text(
                  '将在新标签中打开，不打断智能体',
                  style: TextStyle(fontSize: 12, color: p.agent),
                ),
              ),
            if (!typed) ClipboardLinkBanner(onOpen: _open),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Column(
                children: [
                  if (typed)
                    SuggestionTile(
                      icon: search.isQuery(query)
                          ? LucideIcons.search
                          : LucideIcons.arrowUpRight,
                      title: search.isQuery(query)
                          ? '用${search.engine.label}搜索「$query」'
                          : '前往 $query',
                      query: query,
                      onTap: () => _open(query),
                    ),
                  for (final item in items)
                    SuggestionTile(
                      icon: item.isBookmark
                          ? LucideIcons.star
                          : LucideIcons.history,
                      title: item.title.isEmpty ? item.url : item.title,
                      subtitle: item.title.isEmpty ? null : item.url,
                      query: typed ? query : '',
                      onTap: () => _open(item.url),
                      onFill: () => _fill(item.url),
                    ),
                ],
              ),
            ),
            if (!typed)
              RecentSearchGrid(
                queries: search.recentSearches,
                onTap: _open,
                onClear: () async {
                  await search.clearRecentSearches();
                  if (mounted) setState(() {});
                },
              ),
          ],
        );
      },
    );
  }
}
