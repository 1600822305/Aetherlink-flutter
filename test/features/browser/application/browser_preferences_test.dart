import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_address_controller.dart';
import 'package:aetherlink_flutter/features/browser/application/browser_home_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('isQuery', () {
    final search = BrowserAddressController();

    test('plain words are queries', () {
      expect(search.isQuery('flutter webview'), isTrue);
      expect(search.isQuery('天气'), isTrue);
    });

    test('urls and bare domains are not', () {
      expect(search.isQuery('https://pub.dev/packages'), isFalse);
      expect(search.isQuery('pub.dev'), isFalse);
      expect(search.isQuery('docs.flutter.dev/ui'), isFalse);
      expect(search.isQuery('   '), isFalse);
    });
  });

  test(
    'recent searches are deduped, newest first, capped and persisted',
    () async {
      final search = BrowserAddressController();
      await search.load();
      for (var i = 0; i < 12; i++) {
        await search.rememberSearch('q$i');
      }
      await search.rememberSearch('q5');
      expect(search.recentSearches.first, 'q5');
      expect(search.recentSearches, hasLength(10));
      expect(search.recentSearches.where((q) => q == 'q5'), hasLength(1));

      final reloaded = BrowserAddressController();
      await reloaded.load();
      expect(reloaded.recentSearches, search.recentSearches);

      await reloaded.clearRecentSearches();
      final cleared = BrowserAddressController();
      await cleared.load();
      expect(cleared.recentSearches, isEmpty);
    },
  );

  test('home modules default on and persist toggles', () async {
    final home = BrowserHomePreferences();
    await home.load();
    expect(home.showQuickLinks, isTrue);
    expect(home.showRecent, isTrue);

    var notified = 0;
    home.addListener(() => notified++);
    await home.setShowRecent(false);
    expect(home.showRecent, isFalse);
    expect(notified, 1);

    final reloaded = BrowserHomePreferences();
    await reloaded.load();
    expect(reloaded.showRecent, isFalse);
    expect(reloaded.showQuickLinks, isTrue);
  });
}
