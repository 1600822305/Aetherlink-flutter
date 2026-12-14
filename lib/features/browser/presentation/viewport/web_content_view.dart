import 'package:aetherlink_browser/aetherlink_browser.dart';
import 'package:flutter/material.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_view.dart';
import 'package:aetherlink_flutter/features/browser/presentation/pages/browser_chrome.dart';
import 'package:aetherlink_flutter/shared/widgets/app_toast.dart';

/// 可见的 WebView：渲染智能体与用户共用的同一个会话。
class WebContentView extends StatelessWidget {
  const WebContentView({
    super.key,
    required this.chrome,
    required this.view,
    required this.session,
  });

  final BrowserChrome chrome;
  final BrowserView view;
  final HeadlessBrowserSession session;

  @override
  Widget build(BuildContext context) {
    return CoDriveWebView(
      key: ObjectKey(session),
      session: session,
      isUserControlled: !view.isWatching,
      onPreviewTap: chrome.explainPreview,
      onNavigationBlocked: (message) => AppToast.warning(context, message),
      onScroll: chrome.onPageScroll,
      onNavigationChanged: () =>
          chrome.browser.navigation.syncNavigation(session),
      onProgress: (p) => chrome.progress.value = p,
      onTitleChanged: (_) => chrome.onPageTitleChanged(),
      onUrlChanged: (url) => chrome.onPageUrlChanged(view, session, url),
    );
  }
}
