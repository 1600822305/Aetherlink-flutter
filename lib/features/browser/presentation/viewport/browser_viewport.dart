import 'package:flutter/material.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_view.dart';
import 'package:aetherlink_flutter/features/browser/presentation/pages/browser_chrome.dart';
import 'package:aetherlink_flutter/features/browser/presentation/search/address_suggestion_panel.dart';
import 'package:aetherlink_flutter/features/browser/presentation/viewport/browser_content_view.dart';
import 'package:aetherlink_flutter/features/browser/presentation/viewport/web_content_view.dart';

/// 网页区域：WebView + 覆盖层（起始页 / 错误页 / 地址联想）。
class BrowserViewport extends StatelessWidget {
  const BrowserViewport({super.key, required this.chrome, required this.view});

  final BrowserChrome chrome;
  final BrowserView view;

  @override
  Widget build(BuildContext context) {
    final tabs = chrome.browser.tabs;
    final navigation = chrome.browser.navigation;
    final live = tabs.liveSession(view.id);
    final home = view.isHome;
    final failed = navigation.hasError(view.id) || live?.failedUrl != null;
    final session = live != null && live.isReady && !live.crashed ? live : null;
    // keepAlive 只保留原生实例。卸载 Flutter 视图会断开控制器通道，
    // 错误页和首页必须覆盖在原视图上，才能接收下一次导航回调。
    return Stack(
      fit: StackFit.expand,
      children: [
        if (session != null)
          Offstage(
            offstage: home || failed,
            child: WebContentView(
              key: ObjectKey(session),
              chrome: chrome,
              view: view,
              session: session,
            ),
          ),
        if (session == null || home || failed)
          if (!home && failed && navigation.isNavigating(view.id))
            const Center(child: CircularProgressIndicator(strokeWidth: 2))
          else
            BrowserContentView(chrome: chrome, view: view),
        if (chrome.isEditing && !chrome.isShowingTabs)
          AddressSuggestionPanel(
            controller: chrome.browser.search,
            input: chrome.address,
            currentUrl: home ? null : tabs.urlOf(view.id),
            isWatching: view.isWatching,
            onDismiss: chrome.addressFocus.unfocus,
            onOpen: (input) => chrome.go(view.id, input),
          ),
      ],
    );
  }
}
