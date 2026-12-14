import 'package:aetherlink_browser/aetherlink_browser.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_navigation_controller.dart';
import 'package:aetherlink_flutter/features/browser/application/browser_url_format.dart';

void main() {
  group('browserHostOf', () {
    test('strips www and keeps the host only', () {
      expect(browserHostOf('https://www.example.com/a?b=1'), 'example.com');
      expect(browserHostOf('https://docs.flutter.dev/x'), 'docs.flutter.dev');
    });

    test('blank pages have no host', () {
      expect(browserHostOf(null), '');
      expect(browserHostOf(''), '');
      expect(browserHostOf('about:blank'), '');
    });
  });

  group('browserDisplayOf', () {
    test('search result pages show the query', () {
      final url = Uri.https('www.bing.com', '/search', {
        'q': 'flutter webview',
      }).toString();
      expect(browserDisplayOf(url), 'flutter webview');
    });

    test('other pages show the host', () {
      expect(browserDisplayOf('https://www.pub.dev/packages/x'), 'pub.dev');
    });
  });

  test('browserRawHostOf keeps www for library lists', () {
    expect(browserRawHostOf('https://www.example.com/'), 'www.example.com');
  });

  group('browserErrorMessage', () {
    test('maps known browser failures to user wording', () {
      expect(
        browserErrorMessage(
          const BrowserException(BrowserErrorKind.sessionLimit, 'raw'),
        ),
        '没有可用的浏览器实例，请关闭其他标签后重试',
      );
      expect(
        browserErrorMessage(
          const BrowserException(BrowserErrorKind.navigationTimeout, 'raw'),
        ),
        '网页加载超时，请检查网络后重试',
      );
    });

    test('falls back to the exception message or a generic hint', () {
      expect(
        browserErrorMessage(
          const BrowserException(BrowserErrorKind.sessionGone, '标签已关闭'),
        ),
        '标签已关闭',
      );
      expect(browserErrorMessage(StateError('x')), '浏览器初始化失败，请重试');
    });
  });
}
