import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_html_preview/aetherlink_html_preview.dart';

void main() {
  const csp = 'http-equiv="Content-Security-Policy"';

  group('isHtmlPreviewable', () {
    test('只认 HTML 语言且内容含标签', () {
      expect(isHtmlPreviewable('html', '<div>hi</div>'), isTrue);
      expect(isHtmlPreviewable(' HTM ', '<!DOCTYPE html>'), isTrue);
      expect(isHtmlPreviewable('xhtml', '</p>'), isTrue);
      expect(isHtmlPreviewable('html', 'just text 1 < 2'), isFalse);
      expect(isHtmlPreviewable('xml', '<root/>'), isFalse);
      expect(isHtmlPreviewable('vue', '<template></template>'), isFalse);
    });
  });

  group('prepareHtmlForPreview', () {
    test('完整文档：CSP 注入在 <head> 开头、位于所有脚本之前', () {
      const src =
          '<!DOCTYPE html>\n<html lang="zh">\n<head>\n'
          '<script>alert(1)</script>\n<title>T</title>\n</head>\n'
          '<body></body>\n</html>';
      final out = prepareHtmlForPreview(src);
      expect(out.startsWith('<!DOCTYPE html>'), isTrue);
      expect(out.indexOf(csp), greaterThan(out.indexOf('<head>')));
      expect(out.indexOf(csp), lessThan(out.indexOf('<script>alert')));
      expect(
        out.indexOf(kHtmlPreviewErrorHook),
        lessThan(out.indexOf('<script>alert')),
      );
      expect(out, contains('name="viewport"'));
      expect(csp.allMatches(out).length, 1);
    });

    test('带属性的 <head> 也能识别，且不会误匹配 <header>', () {
      const src = '<html><header>x</header><head data-x="1"></head></html>';
      final out = prepareHtmlForPreview(src);
      expect(out.indexOf(csp), greaterThan(out.indexOf('<head data-x="1">')));
      expect(out, isNot(contains('<head>\n<meta')));
    });

    test('已有 viewport 时不重复补', () {
      const src =
          '<html><head><meta name="viewport" content="width=500">'
          '</head></html>';
      final out = prepareHtmlForPreview(src);
      expect('name="viewport"'.allMatches(out).length, 1);
    });

    test('只有 <html> 没有 <head> 时补一个 head', () {
      final out = prepareHtmlForPreview('<html><body>x</body></html>');
      expect(out, contains('<html><head><meta charset="utf-8">'));
      expect(out.indexOf(csp), lessThan(out.indexOf('<body>')));
    });

    test('片段包成完整文档', () {
      final out = prepareHtmlForPreview(
        '  <div id="app"></div>\n<script>1</script>',
      );
      expect(out.startsWith('<!DOCTYPE html><html><head>'), isTrue);
      expect(out, contains('<body>  <div id="app"></div>'));
      expect(out.indexOf(csp), lessThan(out.indexOf('<script>1')));
    });

    test('注入不增加行数：控制台行号与源码一致', () {
      const sources = [
        '\n\n<!DOCTYPE html>\n<html>\n<head>\n<title>x</title>\n</head>\n'
            '<body>\n<script>oops()</script>\n</body>\n</html>\n',
        '<html>\n<body>\n<p>x</p>\n</body>\n</html>',
        '<div>\n<p>x</p>\n</div>\n<script>\nboom();\n</script>',
        '<!DOCTYPE html>\n<div>\nfragment\n</div>',
      ];
      for (final src in sources) {
        final out = prepareHtmlForPreview(src, viewportWidth: 1280);
        expect(
          '\n'.allMatches(out).length,
          '\n'.allMatches(src).length,
          reason: src,
        );
      }
    });

    test('viewportWidth 替换文档自带的 viewport', () {
      const src =
          '<html><head>'
          "<meta name='viewport' content='width=device-width'>"
          '<META NAME="Viewport" CONTENT="initial-scale=1"/>'
          '</head></html>';
      final out = prepareHtmlForPreview(src, viewportWidth: 768);
      expect(out, contains('<meta name="viewport" content="width=768">'));
      expect(out, isNot(contains('device-width')));
      expect(out.toLowerCase(), isNot(contains('initial-scale=1')));
    });

    test('captureErrors=false 时不注入错误捕获脚本，但仍清空存储', () {
      final out = prepareHtmlForPreview('<div></div>', captureErrors: false);
      expect(out, isNot(contains(kHtmlPreviewErrorHook)));
      expect('<script>'.allMatches(out).length, 1);
      expect(out, contains('<script>$kHtmlPreviewStorageReset</script>'));
    });

    test('清空存储的脚本在页面所有脚本之前、且不含换行', () {
      const src =
          '<!DOCTYPE html>\n<html>\n<head>\n'
          '<script>localStorage.getItem("k")</script>\n</head>\n</html>';
      final out = prepareHtmlForPreview(src);
      final reset = out.indexOf(kHtmlPreviewStorageReset);
      expect(reset, greaterThan(out.indexOf(csp)));
      expect(reset, lessThan(out.indexOf('<script>localStorage')));
      expect(kHtmlPreviewStorageReset, isNot(contains('\n')));
      expect(kHtmlPreviewStorageReset, contains('localStorage.clear()'));
      expect(kHtmlPreviewStorageReset, contains('sessionStorage.clear()'));
    });

    test('CSP 禁止一切网络连接', () {
      expect(kHtmlPreviewCsp, contains("connect-src 'none'"));
      expect(kHtmlPreviewCsp, contains("default-src 'none'"));
      expect(kHtmlPreviewCsp, contains("form-action 'none'"));
    });
  });

  group('extractHtmlTitle', () {
    test('取 title 并解码常见实体', () {
      expect(extractHtmlTitle('<title>\n  A &amp; B  </title>'), 'A & B');
    });

    test('没有或为空时返回 null', () {
      expect(extractHtmlTitle('<div></div>'), isNull);
      expect(extractHtmlTitle('<title>   </title>'), isNull);
    });

    test('过长截断', () {
      final t = extractHtmlTitle('<title>${'x' * 100}</title>', maxLength: 10);
      expect(t, '${'x' * 10}…');
    });
  });

  group('classifyPreviewNavigation', () {
    HtmlPreviewNavigation nav(
      String? url, {
      bool main = true,
      bool initial = false,
    }) => classifyPreviewNavigation(
      url == null ? null : Uri.parse(url),
      isForMainFrame: main,
      isInitialLoad: initial,
    );

    test('预览文档本身与锚点放行', () {
      expect(
        nav('https://preview.aetherlink.invalid/'),
        HtmlPreviewNavigation.allow,
      );
      expect(
        nav('https://preview.aetherlink.invalid/#section'),
        HtmlPreviewNavigation.allow,
      );
      expect(nav('about:blank'), HtmlPreviewNavigation.allow);
    });

    test('同域其它路径或带 query 一律拦', () {
      expect(
        nav('https://preview.aetherlink.invalid/a.html'),
        HtmlPreviewNavigation.block,
      );
      expect(
        nav('https://preview.aetherlink.invalid/?x=1'),
        HtmlPreviewNavigation.block,
      );
    });

    test('data: 只在首次加载的主框架放行', () {
      expect(
        nav('data:text/html,hi', initial: true),
        HtmlPreviewNavigation.allow,
      );
      expect(nav('data:text/html,hi'), HtmlPreviewNavigation.block);
      expect(
        nav('data:text/html,hi', main: false, initial: true),
        HtmlPreviewNavigation.block,
      );
    });

    test('主框架外链交给宿主，子框架外链直接拦', () {
      expect(nav('https://example.com'), HtmlPreviewNavigation.openExternally);
      expect(nav('http://192.168.1.1'), HtmlPreviewNavigation.openExternally);
      expect(nav('mailto:a@b.c'), HtmlPreviewNavigation.openExternally);
      expect(
        nav('https://example.com', main: false),
        HtmlPreviewNavigation.block,
      );
    });

    test('危险协议拦截', () {
      expect(nav('file:///etc/passwd'), HtmlPreviewNavigation.block);
      expect(nav('javascript:alert(1)'), HtmlPreviewNavigation.block);
      expect(nav('intent://scan#Intent;end'), HtmlPreviewNavigation.block);
      expect(nav('about:settings'), HtmlPreviewNavigation.block);
      expect(nav(null), HtmlPreviewNavigation.block);
    });
  });
}
