/// 预览页的「伪源」：一个保留的 `.invalid` 域名（RFC 6761，永不解析）。
///
/// 不用 about:blank / data: 是因为它们是不透明源，模型常写的
/// `localStorage`（小游戏存最高分等）会直接抛 SecurityError；给一个真实的
/// https 源能跑通，而相对路径资源会落到这个不可达域名上，无害失败。
final Uri kHtmlPreviewOrigin = Uri.parse('https://preview.aetherlink.invalid/');

/// 注入到每个预览文档 `<head>` 最前面的 CSP。
///
/// 多条 CSP 取交集，所以模型自带的 CSP 只能收得更紧、放不宽。
/// `connect-src 'none'` 挡住 fetch / XHR / WebSocket / EventSource，页面
/// 拿不到也送不出任何数据；脚本只放行 inline 与常见 CDN。
const String kHtmlPreviewCsp =
    "default-src 'none'; "
    "script-src 'unsafe-inline' 'unsafe-eval' https://cdn.jsdelivr.net "
    'https://unpkg.com https://cdnjs.cloudflare.com https://cdn.tailwindcss.com; '
    "style-src 'unsafe-inline' https:; "
    'img-src data: blob: https:; '
    'font-src data: https:; '
    'media-src data: blob: https:; '
    "connect-src 'none'; "
    "frame-src 'none'; "
    "worker-src 'none'; "
    "object-src 'none'; "
    "form-action 'none'; "
    "base-uri 'none'";

/// 把未捕获异常 / 未处理的 Promise 拒绝转成 `console.error`，带上行列号。
///
/// WebKit 不会把未捕获异常报给 onConsoleMessage；Chromium 会报但不带行号。
/// 两边可能各报一次，由 `HtmlConsoleLog` 按 [normalizeConsoleError] 去重。
/// 跑在页面自己的权限里，不经过任何宿主通道。
const String kHtmlPreviewErrorHook =
    '(function(){'
    "function u(m){m=String(m);return m.indexOf('Uncaught')===0?m:'Uncaught '+m;}"
    "window.addEventListener('error',function(e){"
    'if(!(e instanceof ErrorEvent))return;'
    "var m=u(e.message||'Error');"
    "if(e.lineno)m+=' @ '+e.lineno+':'+(e.colno||0);"
    'console.error(m);});'
    "window.addEventListener('unhandledrejection',function(e){"
    'var r=e.reason,s;'
    "try{s=r instanceof Error?String(r):(typeof r==='object'?JSON.stringify(r):String(r));}"
    'catch(_){s=String(r);}'
    "console.error('Uncaught (in promise) '+s);});"
    '})();';

/// 每次加载先清空本源的 localStorage / sessionStorage / 页面写的 cookie。
///
/// 所有预览都挂在同一个伪源 [kHtmlPreviewOrigin] 上，而存储并不随 WebView
/// 销毁：Android 为了不误清内置浏览器登录态没开 incognito，存储跨 WebView、
/// 跨 App 重启都在；Windows 的预览 profile 在整个进程内共用。不清的话，上一个
/// 页面存的 `todos` / `highScore` 会被下一个用同名 key 的页面读到（格式对不上
/// 就报错，「发给 AI 修复」修的是不存在的问题），「重新运行」也拿不到干净环境，
/// `preview_html` 自检结果还会随历史变化。
///
/// 放在所有页面脚本之前同步执行。IndexedDB 的删除是异步的，没法保证赶在页面
/// 打开数据库之前，这里不处理。
const String kHtmlPreviewStorageReset =
    '(function(){'
    'try{localStorage.clear();}catch(_){}'
    'try{sessionStorage.clear();}catch(_){}'
    "try{document.cookie.split(';').forEach(function(c){"
    "var n=c.split('=')[0].trim();"
    "if(n)document.cookie=n+'=;expires=Thu, 01 Jan 1970 00:00:00 GMT;path=/';"
    '});}catch(_){}'
    '})();';

const Set<String> _kHtmlLanguages = {'html', 'htm', 'xhtml'};

final RegExp _tagLike = RegExp(r'<[a-zA-Z!/]');
final RegExp _headOpen = RegExp(r'<head(\s[^>]*)?>', caseSensitive: false);
final RegExp _htmlOpen = RegExp(r'<html(\s[^>]*)?>', caseSensitive: false);
final RegExp _leadingDoctype = RegExp(
  r'^\s*<!doctype[^>]*>',
  caseSensitive: false,
);
final RegExp _viewportMeta = RegExp(
  r'''<meta[^>]+name\s*=\s*["']?viewport''',
  caseSensitive: false,
);
final RegExp _viewportMetaTag = RegExp(
  r'''<meta\b[^>]*\bname\s*=\s*["']?viewport\b[^>]*>''',
  caseSensitive: false,
);
final RegExp _titleTag = RegExp(
  r'<title[^>]*>([\s\S]*?)</title>',
  caseSensitive: false,
);

/// 代码块语言标签是否属于 HTML。
bool isHtmlLanguage(String language) =>
    _kHtmlLanguages.contains(language.trim().toLowerCase());

/// 代码块是否值得给「预览」入口：语言是 HTML 且内容里真有标签。
bool isHtmlPreviewable(String language, String code) =>
    isHtmlLanguage(language) && _tagLike.hasMatch(code);

/// 把模型输出整理成可安全加载的完整文档：
///   * 完整文档 → 在 `<head>` 开头注入 charset + CSP（缺 viewport 时补上）；
///   * 只有 `<html>` 没有 `<head>` → 补一个 `<head>`；
///   * 片段（只有 `<div>` 之类）→ 包成完整文档。
///
/// 注入点必须在所有 `<script>` 之前，CSP meta 才对它们生效。注入内容一律
/// 不换行：控制台报的行号要和用户看到的源码一一对应，「发给 AI 修复」才不会
/// 指错行。
///
/// [viewportWidth] 非空时替换掉文档自带的 viewport，按固定宽度排版（移动端
/// WebView 会整体缩放到可视宽度，用来模拟平板 / 桌面宽度）。
String prepareHtmlForPreview(
  String source, {
  int? viewportWidth,
  bool captureErrors = true,
}) {
  var html = source;
  final head = StringBuffer()
    ..write('<meta charset="utf-8">')
    ..write(
      '<meta http-equiv="Content-Security-Policy" content="$kHtmlPreviewCsp">',
    );
  if (viewportWidth != null) {
    html = html.replaceAll(_viewportMetaTag, '');
    head.write('<meta name="viewport" content="width=$viewportWidth">');
  } else if (!_viewportMeta.hasMatch(html)) {
    head.write(
      '<meta name="viewport" content="width=device-width, initial-scale=1">',
    );
  }
  head.write('<script>$kHtmlPreviewStorageReset</script>');
  if (captureErrors) head.write('<script>$kHtmlPreviewErrorHook</script>');

  final headMatch = _headOpen.firstMatch(html);
  if (headMatch != null) {
    return html.replaceRange(headMatch.end, headMatch.end, '$head');
  }
  final htmlMatch = _htmlOpen.firstMatch(html);
  if (htmlMatch != null) {
    return html.replaceRange(
      htmlMatch.end,
      htmlMatch.end,
      '<head>$head</head>',
    );
  }
  final body = html.replaceFirst(_leadingDoctype, '');
  return '<!DOCTYPE html><html><head>$head</head><body>$body</body></html>';
}

/// 取 `<title>` 作预览页标题；没有或为空时返回 null。
String? extractHtmlTitle(String source, {int maxLength = 60}) {
  final raw = _titleTag.firstMatch(source)?.group(1);
  if (raw == null) return null;
  var title = raw
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&')
      .trim();
  if (title.isEmpty) return null;
  if (title.length > maxLength) title = '${title.substring(0, maxLength)}…';
  return title;
}
