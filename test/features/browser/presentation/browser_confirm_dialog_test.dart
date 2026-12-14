import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/browser/presentation/dialogs/browser_confirm_dialog.dart';
import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_theme.dart';

void main() {
  Future<bool?> open(WidgetTester tester, String tap) async {
    bool? result;
    await tester.pumpWidget(
      MaterialApp(
        theme: browserTheme(ThemeData.light()),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              result = await showBrowserConfirmDialog(
                context,
                title: '关闭 3 个我的标签？',
                message: '智能体标签不受影响。',
                confirmLabel: '关闭',
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('关闭 3 个我的标签？'), findsOneWidget);
    expect(find.text('智能体标签不受影响。'), findsOneWidget);
    await tester.tap(find.text(tap));
    await tester.pumpAndSettle();
    return result;
  }

  testWidgets('confirm returns true', (tester) async {
    expect(await open(tester, '关闭'), isTrue);
  });

  testWidgets('cancel returns false', (tester) async {
    expect(await open(tester, '取消'), isFalse);
  });
}
