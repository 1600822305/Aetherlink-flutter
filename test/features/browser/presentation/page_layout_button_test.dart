import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_home_preferences.dart';
import 'package:aetherlink_flutter/features/browser/presentation/home/page_layout_button.dart';
import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_theme.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('layout sheet shows both toggles and stays open when flipped', (
    tester,
  ) async {
    final prefs = BrowserHomePreferences();
    await tester.pumpWidget(
      MaterialApp(
        theme: browserTheme(ThemeData.light()),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topRight,
            child: PageLayoutButton(preferences: prefs),
          ),
        ),
      ),
    );
    await tester.tap(find.byTooltip('页面布局'));
    await tester.pumpAndSettle();

    expect(find.text('快捷网址'), findsOneWidget);
    expect(find.text('最近访问'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('最近访问'));
    await tester.pumpAndSettle();
    expect(prefs.showRecent, isFalse);
    expect(prefs.showQuickLinks, isTrue);
    expect(find.text('快捷网址'), findsOneWidget);
  });
}
