import 'package:aetherlink_browser/aetherlink_browser.dart';
import 'package:flutter/material.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_url_format.dart';
import 'package:aetherlink_flutter/features/browser/application/browser_view.dart';
import 'package:aetherlink_flutter/features/browser/presentation/home/browser_start_page.dart';
import 'package:aetherlink_flutter/features/browser/presentation/pages/browser_chrome.dart';
import 'package:aetherlink_flutter/features/browser/presentation/viewport/page_error_view.dart';
import 'package:aetherlink_flutter/features/browser/presentation/viewport/released_placeholder.dart';

/// 没有可渲染的网页时视口里显示什么：起始页、错误页、加载中或已释放占位。
class BrowserContentView extends StatelessWidget {
  const BrowserContentView({
    super.key,
    required this.chrome,
    required this.view,
  });

  final BrowserChrome chrome;
  final BrowserView view;

  static const Widget _loading = Center(
    child: CircularProgressIndicator(strokeWidth: 2),
  );

  @override
  Widget build(BuildContext context) {
    final tabs = chrome.browser.tabs;
    final navigation = chrome.browser.navigation;
    final id = view.id;
    if (view.isHome || id == tabs.draftId && !navigation.hasError(id)) {
      return _startPage();
    }
    final error = navigation.errorOf(id);
    final live = tabs.liveSession(id);
    if (error != null || live?.crashed == true || live?.failedUrl != null) {
      final retry = error?.url ?? live?.failedUrl ?? tabs.urlOf(id);
      final failure = live?.loadFailure;
      final fallback = navigation.httpFallbackFor(id);
      return PageErrorView(
        isTlsError:
            failure == BrowserLoadFailure.certificate ||
            failure == BrowserLoadFailure.tls,
        message:
            error?.message ??
            (live?.crashed == true ? '网页进程已停止' : failure?.message ?? '网页加载失败'),
        host: retry == null ? null : browserHostOf(retry),
        retryLabel: view.isWatching ? '在新标签打开' : '重新加载',
        onRetry: retry == null ? null : () => chrome.go(id, retry),
        onTryHttp: fallback == null ? null : () => chrome.tryHttp(id, fallback),
      );
    }
    if (live != null) return _loading;
    final url = tabs.manager.lastUrlOf(id);
    if (url == null || url.isEmpty) return _startPage();
    // 恢复的用户标签马上会重新加载；智能体标签要等智能体下次操作。
    if (view.isUserTab) return _loading;
    return const ReleasedPlaceholder();
  }

  Widget _startPage() => BrowserStartPage(
    onOpen: (url) => chrome.go(view.id, url),
    onSearch: chrome.addressFocus.requestFocus,
    engine: chrome.browser.search.engine.label,
    onLibrary: chrome.openLibrary,
  );
}
