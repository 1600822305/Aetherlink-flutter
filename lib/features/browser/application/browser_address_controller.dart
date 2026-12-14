import 'package:shared_preferences/shared_preferences.dart';

import 'package:aetherlink_flutter/shared/mcp_tools/browser/browser_library.dart';

enum BrowserSearchEngine {
  bing('必应', 'www.bing.com', '/search', 'q'),
  baidu('百度', 'www.baidu.com', '/s', 'wd'),
  google('Google', 'www.google.com', '/search', 'q'),
  duckDuckGo('DuckDuckGo', 'duckduckgo.com', '/', 'q');

  const BrowserSearchEngine(this.label, this.host, this.path, this.parameter);
  final String label;
  final String host;
  final String path;
  final String parameter;
}

typedef BrowserSuggestion = ({String url, String title, bool isBookmark});

class BrowserAddressController {
  static const _kSearchKey = 'browser.searchEngine';
  static const _kRecentKey = 'browser.recentSearches';
  static const int _kRecentCap = 10;
  BrowserSearchEngine engine = BrowserSearchEngine.bing;

  /// 最近搜索词，新的在前。只记搜索词，不记直接输入的网址。
  List<String> recentSearches = const [];

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_kSearchKey);
    engine =
        BrowserSearchEngine.values.asNameMap()[saved] ??
        BrowserSearchEngine.bing;
    recentSearches = prefs.getStringList(_kRecentKey) ?? const [];
  }

  Future<void> select(BrowserSearchEngine next) async {
    final prefs = await SharedPreferences.getInstance();
    if (await prefs.setString(_kSearchKey, next.name)) engine = next;
  }

  /// 输入会被当作搜索词（而不是网址）时为 true。
  bool isQuery(String value) {
    final url = resolve(value);
    if (url == null) return false;
    return searchText(Uri.parse(url)) == value.trim() &&
        !value.trim().startsWith('https://');
  }

  Future<void> rememberSearch(String query) async {
    final text = query.trim();
    if (text.isEmpty) return;
    recentSearches = [
      text,
      ...recentSearches.where((q) => q != text),
    ].take(_kRecentCap).toList();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_kRecentKey, recentSearches);
    } catch (_) {}
  }

  Future<void> clearRecentSearches() async {
    recentSearches = const [];
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_kRecentKey);
    } catch (_) {}
  }

  String? resolve(String value) {
    final text = value.trim();
    if (text.isEmpty) return null;
    final uri = Uri.tryParse(text);
    if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
      return text;
    }
    if (RegExp(r'^[\w-]+(\.[\w-]+)+(:\d+)?([/?#]\S*)?$').hasMatch(text)) {
      return 'https://$text';
    }
    return Uri.https(engine.host, engine.path, {
      engine.parameter: text,
    }).toString();
  }

  static String? searchText(Uri uri) {
    if (uri.scheme != 'https') return null;
    for (final provider in BrowserSearchEngine.values) {
      if (uri.host == provider.host && uri.path == provider.path) {
        return uri.queryParameters[provider.parameter];
      }
    }
    return null;
  }

  // 仅为用户手输的裸域名提供手动选项，不转发路径、查询参数或重定向目标。
  static Uri? httpOption(String input, String resolved) {
    final host = input.trim().toLowerCase();
    final uri = Uri.tryParse(resolved);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host != host ||
        uri.hasPort ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.path.isNotEmpty) {
      return null;
    }
    return Uri.http(host, '/');
  }

  List<BrowserSuggestion> suggestions(String input) {
    final query = input.trim().toLowerCase();
    final library = BrowserLibrary.instance;
    final matches = <String, BrowserSuggestion>{};
    void add(String url, String title, bool isBookmark) {
      if (query.isNotEmpty &&
          !url.toLowerCase().contains(query) &&
          !title.toLowerCase().contains(query)) {
        return;
      }
      matches.putIfAbsent(
        url,
        () => (url: url, title: title, isBookmark: isBookmark),
      );
    }

    for (final item in library.bookmarks) {
      add(item.url, item.title, true);
      if (matches.length == 4) break;
    }
    for (final item in library.history) {
      add(item.url, item.title, false);
      if (matches.length == 8) break;
    }
    return matches.values.toList();
  }
}
