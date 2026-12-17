import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'console_log.dart';
import 'html_document.dart';
import 'navigation_policy.dart';

/// 可见预览与无头截图共用的同一份锁死配置，两边不能各改各的。
InAppWebViewSettings htmlPreviewWebViewSettings({
  required bool javaScriptEnabled,
}) {
  final isApple =
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.macOS;
  return InAppWebViewSettings(
    javaScriptEnabled: javaScriptEnabled,
    javaScriptCanOpenWindowsAutomatically: false,
    supportMultipleWindows: false,
    allowFileAccess: false,
    allowContentAccess: false,
    allowFileAccessFromFileURLs: false,
    allowUniversalAccessFromFileURLs: false,
    mixedContentMode: MixedContentMode.MIXED_CONTENT_NEVER_ALLOW,
    mediaPlaybackRequiresUserGesture: true,
    geolocationEnabled: false,
    thirdPartyCookiesEnabled: false,
    // 只在 Apple 平台开：那里是每个 WebView 独立的非持久 data store。
    // Android 的 incognito 会调 CookieManager.removeAllCookies()，
    // 把内置浏览器的登录态一起清掉。Windows 靠独立 profile 隔离。
    incognito: isApple,
    // Android 需要这两项才按 viewport width=N 排版并缩放到可视宽度。
    useWideViewPort: true,
    loadWithOverviewMode: true,
    useShouldOverrideUrlLoading: true,
    isInspectable: kDebugMode,
  );
}

InAppWebViewInitialData htmlPreviewInitialData(String document) =>
    InAppWebViewInitialData(
      data: document,
      baseUrl: WebUri(kHtmlPreviewOrigin.toString()),
      mimeType: 'text/html',
      encoding: 'utf-8',
    );

/// 把一次导航请求交给 [classifyPreviewNavigation] 判定。
({HtmlPreviewNavigation decision, Uri? url}) classifyNavigationAction(
  NavigationAction action, {
  required bool isInitialLoad,
}) {
  final raw = action.request.url;
  final url = raw == null ? null : Uri.tryParse(raw.toString());
  return (
    decision: classifyPreviewNavigation(
      url,
      isForMainFrame: action.isForMainFrame,
      isInitialLoad: isInitialLoad,
    ),
    url: url,
  );
}

PermissionResponse denyAllPermissions(PermissionRequest request) =>
    PermissionResponse(
      resources: request.resources,
      action: PermissionResponseAction.DENY,
    );

HtmlConsoleLevel htmlConsoleLevelOf(ConsoleMessageLevel level) {
  if (level == ConsoleMessageLevel.ERROR) return HtmlConsoleLevel.error;
  if (level == ConsoleMessageLevel.WARNING) return HtmlConsoleLevel.warning;
  if (level == ConsoleMessageLevel.DEBUG) return HtmlConsoleLevel.debug;
  if (level == ConsoleMessageLevel.TIP) return HtmlConsoleLevel.info;
  return HtmlConsoleLevel.log;
}
