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
/// 注入点必须在所有 `<script>` 之前，CSP meta 才对它们生效。
String prepareHtmlForPreview(String source) {
  final html = source.trim();
  final head = StringBuffer()
    ..write('<meta charset="utf-8">\n')
    ..write(
      '<meta http-equiv="Content-Security-Policy" content="$kHtmlPreviewCsp">',
    );
  if (!_viewportMeta.hasMatch(html)) {
    head.write(
      '\n<meta name="viewport" '
      'content="width=device-width, initial-scale=1">',
    );
  }

  final headMatch = _headOpen.firstMatch(html);
  if (headMatch != null) {
    return html.replaceRange(headMatch.end, headMatch.end, '\n$head');
  }
  final htmlMatch = _htmlOpen.firstMatch(html);
  if (htmlMatch != null) {
    return html.replaceRange(
      htmlMatch.end,
      htmlMatch.end,
      '\n<head>\n$head\n</head>',
    );
  }
  final body = html.replaceFirst(_leadingDoctype, '').trim();
  return '<!DOCTYPE html>\n<html>\n<head>\n$head\n</head>\n'
      '<body>\n$body\n</body>\n</html>';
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
