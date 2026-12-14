import 'package:flutter/material.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_view.dart';
import 'package:aetherlink_flutter/features/browser/presentation/codrive/watch_frame.dart';
import 'package:aetherlink_flutter/features/browser/presentation/pages/browser_chrome.dart';
import 'package:aetherlink_flutter/features/browser/presentation/search/search_suggestions.dart';
import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';
import 'package:aetherlink_flutter/features/browser/presentation/viewport/browser_content_view.dart';
import 'package:aetherlink_flutter/features/browser/presentation/viewport/web_content_view.dart';

/// 网页区域：WebView + 覆盖层（起始页 / 错误页 / 旁观描边 / 宽屏联想面板）。
class BrowserViewport extends StatelessWidget {
  const BrowserViewport({
    super.key,
    required this.chrome,
    required this.view,
    this.showInlineSuggestions = false,
  });

  final BrowserChrome chrome;
  final BrowserView view;

  /// 宽屏在网页上方覆盖联想；手机用全屏搜索页，不在这里显示。
  final bool showInlineSuggestions;

  @override
  Widget build(BuildContext context) {
    final tabs = chrome.browser.tabs;
    final navigation = chrome.browser.navigation;
    final live = tabs.liveSession(view.id);
    final home = view.isHome;
    final failed = navigation.hasError(view.id) || live?.failedUrl != null;
    final session = live != null && live.isReady && !live.crashed ? live : null;
    final showingPage = session != null && !home && !failed;
    // keepAlive 只保留原生实例。卸载 Flutter 视图会断开控制器通道，
    // 错误页和首页必须覆盖在原视图上，才能接收下一次导航回调。
    return Stack(
      fit: StackFit.expand,
      children: [
        if (session != null)
          Offstage(
            offstage: !showingPage,
            child: WebContentView(
              key: ObjectKey(session),
              chrome: chrome,
              view: view,
              session: session,
            ),
          ),
        if (!showingPage)
          if (!home && failed && navigation.isNavigating(view.id))
            const Center(child: CircularProgressIndicator(strokeWidth: 2))
          else
            BrowserContentView(chrome: chrome, view: view),
        if (showingPage && view.isWatching) const WatchFrame(),
        if (showInlineSuggestions && chrome.isEditing && !chrome.isShowingTabs)
          TextFieldTapRegion(
            child: Material(
              color: BrowserPalette.of(context).card,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: SearchSuggestions(chrome: chrome, view: view),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
