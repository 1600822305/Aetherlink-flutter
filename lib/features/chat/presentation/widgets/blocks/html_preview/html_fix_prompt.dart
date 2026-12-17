/// 「发给 AI 修复」插入输入框的文本。
///
/// 源码不长时一并附上：对话可能已被压缩、或换了模型，不能假设模型还记得
/// 它当初输出的那段代码。太长就只发报错并点名标题，避免把输入框撑爆。
String buildHtmlFixPrompt({
  required String errors,
  required String source,
  String? title,
  int maxSourceLength = 12000,
}) {
  final name = title == null ? '这段 HTML' : '「$title」这个 HTML 页面';
  final buf = StringBuffer()
    ..writeln('$name在预览时报错了，请帮我修复，并给出完整的修复后代码。')
    ..writeln()
    ..writeln('报错信息（行号对应源码）：')
    ..writeln('```text')
    ..writeln(errors.trim())
    ..writeln('```');
  if (source.length <= maxSourceLength) {
    buf
      ..writeln()
      ..writeln('源码：')
      ..writeln('```html')
      ..writeln(source.trimRight())
      ..writeln('```');
  } else {
    buf
      ..writeln()
      ..writeln('（源码较长未附上，就是你上面输出的那段 HTML。）');
  }
  return buf.toString().trimRight();
}
