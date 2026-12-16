import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'html_document.dart';
import 'navigation_policy.dart';
import 'windows_environment.dart';

/// 跑不可信 HTML 的 WebView：配置锁死，不暴露任何宿主能力。
///
/// 安全边界（改这里之前先想清楚威胁模型）：
///   * 有意**不**注册 `addJavaScriptHandler`、不注入任何 userScript ——
///     页面摸不到 Dart 侧；
///   * 文件 / content 访问全关，文档挂在不可达的 [kHtmlPreviewOrigin] 上；
///   * CSP（[kHtmlPreviewCsp]）禁掉一切 fetch/XHR/WebSocket；
///   * 所有离开本文档的导航都拦下，http(s) 链接交给 [onExternalLink]；
///   * 新窗口、权限（定位/相机/麦克风）一律拒绝。
///
/// [html] 只在创建时读取一次；要「重新运行」或切换 [javaScriptEnabled]，
/// 由调用方换 key 重建整个 WebView，保证每次都是干净的运行环境。
class SandboxedHtmlView extends StatefulWidget {
  const SandboxedHtmlView({
    required this.html,
    this.javaScriptEnabled = true,
    this.onExternalLink,
    this.onProgress,
    super.key,
  });

  final String html;
  final bool javaScriptEnabled;

  /// 页面点了外链（已被拦下）。由宿主决定是否确认后在外部打开。
  final ValueChanged<Uri>? onExternalLink;

  /// 加载进度 0..1。
  final ValueChanged<double>? onProgress;

  @override
  State<SandboxedHtmlView> createState() => _SandboxedHtmlViewState();
}

class _SandboxedHtmlViewState extends State<SandboxedHtmlView> {
  late final String _document = prepareHtmlForPreview(widget.html);
  late final Future<WebViewEnvironment?> _environment =
      HtmlPreviewWindowsEnvironment.instance.get();
  bool _awaitingInitialLoad = true;

  InAppWebViewSettings _settings() {
    final isApple =
        defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.macOS;
    return InAppWebViewSettings(
      javaScriptEnabled: widget.javaScriptEnabled,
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
      useShouldOverrideUrlLoading: true,
      isInspectable: kDebugMode,
    );
  }

  Future<NavigationActionPolicy?> _police(
    InAppWebViewController _,
    NavigationAction action,
  ) async {
    final raw = action.request.url;
    final url = raw == null ? null : Uri.tryParse(raw.toString());
    final decision = classifyPreviewNavigation(
      url,
      isForMainFrame: action.isForMainFrame,
      isInitialLoad: _awaitingInitialLoad,
    );
    switch (decision) {
      case HtmlPreviewNavigation.allow:
        return NavigationActionPolicy.ALLOW;
      case HtmlPreviewNavigation.openExternally:
        if (mounted && url != null) widget.onExternalLink?.call(url);
        return NavigationActionPolicy.CANCEL;
      case HtmlPreviewNavigation.block:
        return NavigationActionPolicy.CANCEL;
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<WebViewEnvironment?>(
      future: _environment,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _ErrorPlaceholder(
            message:
                '无法初始化 WebView（Windows 需要安装 WebView2 Runtime）\n'
                '${snapshot.error}',
          );
        }
        if (snapshot.connectionState != ConnectionState.done) {
          return const SizedBox.expand();
        }
        return InAppWebView(
          webViewEnvironment: snapshot.data,
          initialData: InAppWebViewInitialData(
            data: _document,
            baseUrl: WebUri(kHtmlPreviewOrigin.toString()),
            mimeType: 'text/html',
            encoding: 'utf-8',
          ),
          initialSettings: _settings(),
          shouldOverrideUrlLoading: _police,
          onCreateWindow: (_, __) async => false,
          onPermissionRequest: (_, request) async => PermissionResponse(
            resources: request.resources,
            action: PermissionResponseAction.DENY,
          ),
          onProgressChanged: (_, progress) {
            if (mounted) widget.onProgress?.call(progress / 100);
          },
          onLoadStop: (_, __) {
            _awaitingInitialLoad = false;
            if (mounted) widget.onProgress?.call(1);
          },
        );
      },
    );
  }
}

class _ErrorPlaceholder extends StatelessWidget {
  const _ErrorPlaceholder({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          message,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 13, color: color),
        ),
      ),
    );
  }
}
