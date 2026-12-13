import 'dart:async';
import 'dart:io';

import 'package:aetherlink_browser/aetherlink_browser.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('切换网址时不必等待旧域名解析，同一标签可继续导航', () async {
    final started = Completer<void>();
    final delayed = Completer<List<InternetAddress>>();
    final superseded = Completer<void>();
    final session = HeadlessBrowserSession(
      urlPolicy: UrlPolicy(
        resolver: (host) {
          if (host == 'missing.invalid') {
            started.complete();
            return delayed.future;
          }
          return Future.value([InternetAddress('93.184.216.34')]);
        },
      ),
    );
    final manager = BrowserSessionManager(factory: () => session);
    addTearDown(manager.closeAll);
    final first = manager.run(
      (_) => session.open(
        'https://missing.invalid',
        superseded: superseded.future,
      ),
    );
    await started.future;
    final cancelled = expectLater(first, throwsA(isA<BrowserException>()));
    final next = manager.run((s) {
      expect(s, same(session));
      return session.urlPolicy.validate('https://example.com');
    });
    superseded.complete();
    expect(
      (await next.timeout(const Duration(seconds: 2))).host,
      'example.com',
    );
    await cancelled;
    delayed.completeError(const SocketException('host not found'));
    await Future<void>.delayed(Duration.zero);
    expect(session.failedUrl, isNull);
  });
}
