import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gpt_markdown/gpt_markdown.dart';

/// 契约测试：`AppMarkdown` 依赖 gpt_markdown `codeBuilder` 的第 4 个参数
/// `closed` 判断 fence 是否已闭合，流式输出时据此决定是否给 HTML 预览入口。
/// 升级 gpt_markdown 时这里会先报出语义变化。
void main() {
  Future<List<bool>> closedFlags(WidgetTester tester, String markdown) async {
    final seen = <bool>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GptMarkdown(
            markdown,
            codeBuilder: (context, name, code, closed) {
              seen.add(closed);
              return Text(code);
            },
          ),
        ),
      ),
    );
    return seen;
  }

  testWidgets('已闭合的 fence 传 closed=true', (tester) async {
    final flags = await closedFlags(tester, '```html\n<div>hi</div>\n```');
    expect(flags, isNotEmpty);
    expect(flags.last, isTrue);
  });

  testWidgets('未闭合的 fence（流式中途）传 closed=false', (tester) async {
    final flags = await closedFlags(tester, '```html\n<div>hi</div>\n<p>');
    expect(flags, isNotEmpty);
    expect(flags.last, isFalse);
  });
}
