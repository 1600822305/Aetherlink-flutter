import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/core/database/app_database.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_controller.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_providers.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_state.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_block.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_block_status.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_role.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_status.dart';
import 'package:aetherlink_flutter/features/chat/presentation/mobile/chat_page/message_list_view.dart';
import 'package:aetherlink_flutter/features/chat/presentation/mobile/chat_page/message_row_decorations.dart';
import 'package:aetherlink_flutter/shared/widgets/auto_scroll_controller.dart';

Future<ScrollPosition> _openChat(
  WidgetTester tester,
  int count, {
  bool showPrompt = false,
  String Function(int)? content,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(400, 800);
  addTearDown(tester.view.reset);
  final db = AppDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  final messages = List.generate(count, (i) {
    final text = content?.call(i) ?? 'message $i';
    return ChatMessageView(
      id: 'm$i',
      role: i.isEven ? MessageRole.user : MessageRole.assistant,
      status: i == count - 1 ? MessageStatus.streaming : MessageStatus.success,
      text: text,
      blocks: [
        MessageBlock.mainText(
          id: 'b$i',
          messageId: 'm$i',
          status: MessageBlockStatus.success,
          createdAt: DateTime(2026),
          content: text,
        ),
      ],
    );
  });
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWith((ref) => db),
        debugChatSeedProvider.overrideWith((ref) async {}),
        chatControllerProvider.overrideWithBuild(
          (ref, notifier) => ChatState(messages: messages, isStreaming: true),
        ),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: ChatMessageList(showSystemPromptBubble: showPrompt),
        ),
      ),
    ),
  );
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 30));
  }
  return tester
      .widget<Scrollable>(
        find.byWidgetPredicate(
          (w) => w is Scrollable && w.controller is AutoFollowScrollController,
        ),
      )
      .controller!
      .position;
}

({String id, double top}) _visibleRow(WidgetTester tester) {
  final rows = find.byType(KeepAliveItem);
  for (final element in rows.evaluate()) {
    final rect = tester.getRect(find.byElementPredicate((e) => e == element));
    if (rect.contains(const Offset(200, 200))) {
      return (
        id: (element.widget.key as ValueKey<String>).value,
        top: rect.top,
      );
    }
  }
  throw StateError('No message at y=200');
}

void main() {
  for (final count in [30, 31, 60, 1000]) {
    for (final drag in [false, true]) {
      final input = drag ? 'drag' : 'wheel';
      testWidgets(
        '$count messages preserve the visible row during $input pagination',
        (tester) async {
          final position = await _openChat(tester, count);
          expect(position.extentAfter, closeTo(0, 1));
          position.pointerScroll(220 - position.pixels);
          await tester.pump();
          final gesture = drag
              ? await tester.startGesture(const Offset(200, 100))
              : null;
          if (gesture != null) {
            await gesture.moveBy(const Offset(0, 40));
            await gesture.moveBy(Offset(0, position.pixels - 150));
          } else {
            position.pointerScroll(150 - position.pixels);
          }
          await tester.pump();
          expect(position.pixels, closeTo(150, 1));
          final before = _visibleRow(tester);
          for (var i = 0; i < 3; i++) {
            await tester.pump(const Duration(milliseconds: 16));
            final after = _visibleRow(tester);
            expect(after.id, before.id);
            expect(after.top, closeTo(before.top, 1));
          }
          if (count > 30) expect(position.extentBefore, greaterThan(150));
          await gesture?.up();
          await tester.pump(const Duration(milliseconds: 160));
        },
      );
    }
  }

  testWidgets(
    'consecutive page turns reach the first message and return to the bottom',
    (tester) async {
      final position = await _openChat(tester, 60);
      for (var page = 0; page < 4; page++) {
        position.pointerScroll(-position.pixels);
        await tester.pump();
        final before = _visibleRow(tester);
        await tester.pump();
        final after = _visibleRow(tester);
        expect(after.id, before.id);
        expect(after.top, closeTo(before.top, 1));
        expect(position.extentBefore, greaterThan(0));
      }
      position.pointerScroll(-position.pixels);
      await tester.pump();
      expect(
        tester.getTopLeft(find.byType(KeepAliveItem).first).dy,
        closeTo(8, 1),
      );
      expect(
        tester.widget<KeepAliveItem>(find.byType(KeepAliveItem).first).key,
        const ValueKey('m0'),
      );
      position.pointerScroll(position.extentAfter);
      await tester.pump();
      expect(position.extentAfter, closeTo(0, 1));
    },
  );

  testWidgets(
    'last page with a prompt, mixed heights and a deferred code block',
    (tester) async {
      final position = await _openChat(
        tester,
        37,
        showPrompt: true,
        content: (i) => i == 6
            ? '```dart\n${'final value = 123;\n' * 120}```'
            : 'row $i\n' * (i % 5 + 1),
      );
      position.pointerScroll(150 - position.pixels);
      await tester.pump();
      final before = _visibleRow(tester);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        final after = _visibleRow(tester);
        expect(after.id, before.id);
        expect(after.top, closeTo(before.top, 1));
      }
      await tester.pump(const Duration(milliseconds: 160));
    },
  );

  testWidgets('a fling keeps moving through a page boundary', (tester) async {
    final position = await _openChat(tester, 100);
    position.pointerScroll(255 - position.pixels);
    await tester.pump();
    (position as ScrollPositionWithSingleContext).goBallistic(-1200);
    await tester.pump();
    final before = _visibleRow(tester);
    final row = find.byWidgetPredicate(
      (w) => w is KeepAliveItem && w.key == ValueKey(before.id),
    );
    var lastTop = before.top;
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final top = tester.getTopLeft(row).dy;
      expect(top - lastTop, inInclusiveRange(-1, 21));
      lastTop = top;
    }
    expect(lastTop - before.top, greaterThan(100));
    expect(position.extentBefore, greaterThan(255));
    await tester.pump(const Duration(milliseconds: 160));
  });
}
