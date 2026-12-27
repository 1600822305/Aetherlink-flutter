import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/chat/application/sidebar/sidebar_settings_controller.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/sidebar_settings.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/chat_navigation.dart';
import 'package:aetherlink_flutter/shared/widgets/paint_cache.dart';

void main() {
  late ValueNotifier<bool> sliding;
  late ValueNotifier<bool> covered;

  Future<void> open(WidgetTester tester) async {
    sliding = ValueNotifier(false);
    covered = ValueNotifier(false);
    final scrolling = ValueNotifier(false);
    addTearDown(scrolling.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sidebarSettingsControllerProvider.overrideWithBuild(
            (ref, notifier) => const SidebarSettings(
              messageNavigation: MessageNavigation.buttons,
            ),
          ),
        ],
        child: MaterialApp(
          home: ValueListenableBuilder(
            valueListenable: covered,
            builder: (_, value, child) =>
                TickerMode(enabled: !value, child: child!),
            child: PaintCache(
              active: sliding,
              child: ChatNavigationOverlay(isScrolling: scrolling),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
  }

  double opacity(WidgetTester tester) => tester
      .widgetList<FadeTransition>(find.byType(FadeTransition))
      .last
      .opacity
      .value;

  /// 每 8 毫秒看一次（相当于 120Hz 屏幕），返回透明度变了几次、有过哪些值。
  Future<({int changes, Set<double> values})> watch(
    WidgetTester tester,
    int ms,
  ) async {
    var changes = 0;
    var last = opacity(tester);
    final values = {last};
    for (var t = 0; t < ms; t += 8) {
      await tester.pump(const Duration(milliseconds: 8));
      expect(tester.binding.transientCallbackCount, 0, reason: '不该有逐帧动画');
      final now = opacity(tester);
      if (now != last) changes++;
      values.add(last = now);
    }
    return (changes: changes, values: values);
  }

  testWidgets('一直在呼吸，但每秒只画约 10 帧', (tester) async {
    await open(tester);
    final seen = await watch(tester, 8000);
    expect(seen.changes, inInclusiveRange(60, 85));
    expect(seen.values.reduce((a, b) => a < b ? a : b), closeTo(0.3, 0.02));
    expect(seen.values.reduce((a, b) => a > b ? a : b), closeTo(0.7, 0.02));
  });

  testWidgets('侧栏滑动时停住，滑完接着呼吸', (tester) async {
    await open(tester);
    await watch(tester, 1000);
    sliding.value = true;
    await tester.pump();
    expect((await watch(tester, 1000)).changes, 0);
    sliding.value = false;
    await tester.pump();
    expect((await watch(tester, 1000)).values.length, greaterThan(5));
  });

  testWidgets('被别的页面盖住时完全不画，回来后继续', (tester) async {
    await open(tester);
    covered.value = true;
    await tester.pump(const Duration(milliseconds: 200));
    expect((await watch(tester, 1000)).changes, 0);
    covered.value = false;
    await tester.pump();
    expect((await watch(tester, 1000)).values.length, greaterThan(5));
  });
}