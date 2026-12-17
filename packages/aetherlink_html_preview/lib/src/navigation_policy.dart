import 'html_document.dart';

/// 预览 WebView 对一次导航请求的处置。
enum HtmlPreviewNavigation {
  /// 放行（首次加载、同页锚点、about:blank/srcdoc）。
  allow,

  /// 拦下，并交给宿主询问用户是否在外部浏览器打开。
  openExternally,

  /// 直接拦下。
  block,
}

const Set<String> _kExternalSchemes = {'http', 'https', 'mailto', 'tel'};

/// 纯函数导航策略：预览页只允许停留在自己的文档上，其余一律不在
/// WebView 内加载。
///
/// [isInitialLoad] 只在首次 onLoadStop 之前为 true：部分平台（Windows
/// NavigateToString）首次加载会以 data: URL 走导航回调，此后再出现的
/// data: 顶层导航就是页面自己发起的——那份文档不带我们注入的 CSP，必须拦。
HtmlPreviewNavigation classifyPreviewNavigation(
  Uri? url, {
  required bool isForMainFrame,
  required bool isInitialLoad,
}) {
  if (url == null) return HtmlPreviewNavigation.block;
  final scheme = url.scheme.toLowerCase();
  if (scheme == 'about') {
    return url.path == 'blank' || url.path == 'srcdoc'
        ? HtmlPreviewNavigation.allow
        : HtmlPreviewNavigation.block;
  }
  if (scheme == 'data') {
    return isInitialLoad && isForMainFrame
        ? HtmlPreviewNavigation.allow
        : HtmlPreviewNavigation.block;
  }
  if (_isPreviewHost(url)) {
    // 伪源下的其它路径不可达，也不该劝用户去外部打开一个 .invalid 地址。
    return _isPreviewDocument(url)
        ? HtmlPreviewNavigation.allow
        : HtmlPreviewNavigation.block;
  }
  if (isForMainFrame && _kExternalSchemes.contains(scheme)) {
    return HtmlPreviewNavigation.openExternally;
  }
  return HtmlPreviewNavigation.block;
}

bool _isPreviewHost(Uri url) =>
    url.scheme.toLowerCase() == kHtmlPreviewOrigin.scheme &&
    url.host.toLowerCase() == kHtmlPreviewOrigin.host;

bool _isPreviewDocument(Uri url) =>
    (url.path.isEmpty || url.path == '/') && !url.hasQuery;
