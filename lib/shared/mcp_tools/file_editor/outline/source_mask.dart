/// 保留换行和列位置，避免把注释、文档字符串里的示例当成声明。
String maskSource(
  String source, {
  required bool python,
  required bool javascript,
}) {
  final out = StringBuffer();
  var depth = 0;
  var quote = '';
  var lineComment = false;
  var escaped = false;
  for (var i = 0; i < source.length; i++) {
    final c = source[i];
    if (c == '\n') {
      out.write(c);
      lineComment = false;
      if (!escaped && quote.length == 1 && quote != '\x60') {
        quote = '';
      }
      escaped = false;
    } else if (lineComment) {
      out.write(' ');
    } else if (depth > 0) {
      if (source.startsWith('*/', i)) {
        depth--;
        out.write('  ');
        i++;
      } else if (source.startsWith('/*', i) && !javascript) {
        depth++;
        out.write('  ');
        i++;
      } else {
        out.write(' ');
      }
    } else if (quote.isNotEmpty) {
      if (!escaped && source.startsWith(quote, i)) {
        out.write(' ' * quote.length);
        i += quote.length - 1;
        quote = '';
      } else {
        out.write(' ');
      }
      escaped = !escaped && c == '\\';
    } else if (python ? c == '#' : source.startsWith('//', i)) {
      lineComment = true;
      out.write(' ');
    } else if (!python && source.startsWith('/*', i)) {
      depth = 1;
      out.write('  ');
      i++;
    } else if (c == '"' || c == "'" || (javascript && c == '\x60')) {
      quote = !javascript && source.startsWith(c * 3, i) ? c * 3 : c;
      out.write(' ' * quote.length);
      i += quote.length - 1;
      escaped = false;
    } else {
      out.write(c);
    }
  }
  return out.toString();
}
