import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/chat/domain/entities/message_block.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_block_status.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/blocks/world_book_injection_block_view.dart';

void main() {
  Future<void> pump(
    WidgetTester tester, {
    List<String> entries = const [],
    List<String> skipped = const [],
  }) => tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: WorldBookInjectionBlockView(
          block: WorldBookInjectionBlock(
            id: 'b',
            messageId: 'm',
            status: MessageBlockStatus.success,
            createdAt: DateTime(2026),
            count: entries.length,
            entries: entries,
            reasons: [for (final _ in entries) '常驻'],
            skipped: skipped,
          ),
        ),
      ),
    ),
  );

  testWidgets('lists entries dropped by the budget with the reason', (
    tester,
  ) async {
    await pump(tester, entries: ['Small'], skipped: ['Big']);
    expect(find.text('本轮注入 1 条世界书 · 1 条超出上限'), findsOneWidget);
    await tester.tap(find.textContaining('本轮注入'));
    await tester.pump();
    expect(find.text('常驻'), findsOneWidget);
    expect(find.text('Big'), findsOneWidget);
    expect(find.text('超出注入上限，未注入'), findsOneWidget);
  });

  testWidgets('says nothing about the budget when nothing was dropped', (
    tester,
  ) async {
    await pump(tester, entries: ['Small']);
    await tester.tap(find.text('本轮注入 1 条世界书'));
    await tester.pump();
    expect(find.textContaining('上限'), findsNothing);
  });
}
