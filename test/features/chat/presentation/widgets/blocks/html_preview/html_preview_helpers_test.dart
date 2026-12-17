import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/chat/presentation/widgets/blocks/html_preview/bare_html_fence.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/blocks/html_preview/html_fix_prompt.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/blocks/markdown_body.dart';

void main() {
  group('fenceBareHtmlDocuments', () {
    test('没有 HTML 文档时原样返回（同一实例）', () {
      const md = '普通回答，<b>加粗</b> 和 `<html>` 行内代码。\n\n- 列表';
      expect(identical(fenceBareHtmlDocuments(md), md), isTrue);
    });

    test('完整文档包成 html 代码块，前后文字保留', () {
      const md =
          '下面是页面：\n\n<!DOCTYPE html>\n<html>\n<head></head>\n\n'
          '<body>\n\n<p>x</p>\n</body>\n</html>\n\n说明文字';
      final out = fenceBareHtmlDocuments(md);
      expect(
        out,
        '下面是页面：\n\n```html\n<!DOCTYPE html>\n<html>\n<head></head>\n\n'
        '<body>\n\n<p>x</p>\n</body>\n</html>\n```\n\n说明文字',
      );
    });

    test('包好的文档在分块时留在同一块（文档内空行不再切断）', () {
      final body = List.filled(400, '<p>line</p>\n').join('\n');
      final md = '前言\n\n<html lang="zh">\n<body>\n$body</body>\n</html>\n\n尾声';
      final chunks = splitMarkdownChunks(
        fenceBareHtmlDocuments(md),
        chunkSize: 200,
      );
      final withDoc = chunks.where((c) => c.contains('<html')).single;
      expect(withDoc, contains('</html>'));
      expect(withDoc, contains('```html'));
    });

    test('流式中途还没有 </html>：只补开头 fence', () {
      const md = '<!doctype html>\n<html>\n<body>\n<div>';
      expect(fenceBareHtmlDocuments(md), '```html\n$md');
    });

    test('已在代码块里的 HTML 不重复包', () {
      const md =
          '```html\n<!DOCTYPE html>\n<html></html>\n```\n\n~~~\n<html>\n~~~';
      expect(fenceBareHtmlDocuments(md), md);
    });

    test('段落中间的 <html 和缩进代码块不处理', () {
      const md = '说一下 <html> 标签的作用\n\n    <html>\n    </html>';
      expect(fenceBareHtmlDocuments(md), md);
    });

    test('文档内含 ``` 时放弃包裹，避免提前闭合', () {
      const md = '<html>\n<pre>```</pre>\n</html>';
      expect(fenceBareHtmlDocuments(md), md);
    });

    test('多个文档各自成块', () {
      const md = '<html><body>a</body></html>\n\n中间\n\n<html>\nb\n</html>';
      final out = fenceBareHtmlDocuments(md);
      expect('```html'.allMatches(out).length, 2);
      expect(out, contains('\n\n中间\n\n'));
    });
  });

  group('buildHtmlFixPrompt', () {
    test('附带报错与源码', () {
      final p = buildHtmlFixPrompt(
        errors: '[error] Uncaught ReferenceError: x is not defined @ 3:1\n',
        source: '<script>x()</script>\n',
        title: '计算器',
      );
      expect(p, startsWith('「计算器」这个 HTML 页面在预览时报错了'));
      expect(p, contains('```text\n[error] Uncaught ReferenceError'));
      expect(p, contains('```html\n<script>x()</script>\n```'));
    });

    test('源码过长时不附源码', () {
      final p = buildHtmlFixPrompt(
        errors: 'e',
        source: 'x' * 50,
        maxSourceLength: 10,
      );
      expect(p, startsWith('这段 HTML'));
      expect(p, isNot(contains('```html')));
      expect(p, contains('源码较长未附上'));
    });
  });
}
