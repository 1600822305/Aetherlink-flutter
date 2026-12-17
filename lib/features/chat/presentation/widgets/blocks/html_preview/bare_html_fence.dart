/// 把助手消息里没包代码块的完整 HTML 文档包成 ```html 代码块。
///
/// 模型有时直接输出 `<!DOCTYPE html>…</html>` 而不加 fence：交给 Markdown
/// 渲染只会得到一屏乱码，HTML 里的空行还会被分块逻辑切碎。先在文本层包成
/// fence，就能走代码块 + 预览的同一条路径，分块也会把整个文档留在一块里。
///
/// 只认「行首起的完整文档」（`<!DOCTYPE html` 或 `<html`），段落里的零散
/// 标签保持原样。还没出现 `</html>`（流式输出中）时只补开头 fence、不补结尾，
/// 代码块按未闭合处理，不会提前给预览入口。
String fenceBareHtmlDocuments(String markdown) {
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
final RegExp _docStart = RegExp(
  r'^ {0,3}<(!doctype\s+html|html(\s|>|$))',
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
