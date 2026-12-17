/// 把助手消息里没包代码块的完整 HTML 文档包成 ```html 代码块。
///
/// 模型有时直接输出 `<!DOCTYPE html>…</html>` 而不加 fence：交给 Markdown
/// 渲染只会得到一屏乱码，HTML 里的空行还会被分块逻辑切碎。先在文本层包成
/// fence，就能走代码块 + 预览的同一条路径，分块也会把整个文档留在一块里。
///
/// 只认「行首起的完整文档」，段落里的零散标签保持原样。起始行必须**像一行
/// 标签**：`<!DOCTYPE html>` / `<html …>` 之后，本行剩下的部分要么为空、要么
/// 以 `<` 开头（参考 CommonMark HTML 块第 7 类「标签须独占一行」的规则）。
/// 这样 `<html lang="zh-CN"> 里的 lang 属性…` 这种恰好以标签开头的说明文字
/// 不会被当成文档开头——无论后面有没有真正的文档、消息是否还在输出。
/// 起始行是 `<html` 且属性折到下一行的写法也认。
///
/// 还没出现 `</html>` 时：
///   * [isStreaming] 为 true（文档还在往外吐）→ 只补开头 fence、不补结尾，
///     代码块按未闭合处理，不会提前给预览入口；
///   * 消息已结束 → 不包。这时多半是正文里恰好以 `<html …>` 开头的一行文字
///     （比如讲 `<html lang>` 属性），补了开头 fence 会把后面整条消息吞进代码块，
///     而且消息结束后代码块算「已完成」，还会冒出一个预览按钮。
String fenceBareHtmlDocuments(String markdown, {bool isStreaming = false}) {
  if (!_quickCheck.hasMatch(markdown)) return markdown;

  final lines = markdown.split('\n');
  final out = <String>[];
  String? openFence;
  var changed = false;

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (openFence != null) {
      out.add(line);
      if (_isClosingFence(line, openFence)) openFence = null;
      continue;
    }
    final fence = _fenceOpen.firstMatch(line);
    if (fence != null) {
      openFence = fence.group(1);
      out.add(line);
      continue;
    }
    if (!_docStart.hasMatch(line)) {
      out.add(line);
      continue;
    }

    var end = -1;
    for (var j = i; j < lines.length; j++) {
      if (_docEnd.hasMatch(lines[j])) {
        end = j;
        break;
      }
    }
    if (end == -1 && !isStreaming) {
      out.add(line);
      continue;
    }
    final last = end == -1 ? lines.length - 1 : end;
    final doc = lines.sublist(i, last + 1);
    if (doc.any((l) => l.contains('```'))) {
      out.add(line);
      continue;
    }
    out
      ..add('```html')
      ..addAll(doc);
    if (end != -1) out.add('```');
    changed = true;
    i = last;
  }
  return changed ? out.join('\n') : markdown;
}

final RegExp _quickCheck = RegExp(
  r'^ {0,3}<(!doctype\s+html|html[\s>])',
  caseSensitive: false,
  multiLine: true,
);

/// 文档起始行：doctype / `<html …>` 标签（或属性折行的 `<html`）之后只能是
/// 空白，或紧跟下一个标签。
final RegExp _docStart = RegExp(
  r'^ {0,3}(?:<!doctype\s+html\b[^>]*>|<html(?:\s[^>]*)?>|<html\s*$)'
  r'\s*(?:<.*)?$',
  caseSensitive: false,
);
final RegExp _docEnd = RegExp(r'</html\s*>', caseSensitive: false);
final RegExp _fenceOpen = RegExp(r'^ {0,3}(`{3,}|~{3,})');

bool _isClosingFence(String line, String open) {
  final t = line.trimLeft();
  final ch = open[0];
  var n = 0;
  while (n < t.length && t[n] == ch) {
    n++;
  }
  return n >= open.length && t.substring(n).trim().isEmpty;
}
