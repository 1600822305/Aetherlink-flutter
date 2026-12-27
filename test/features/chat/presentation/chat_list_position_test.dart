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

class _Chat extends ChatController {
  _Chat(this.initial);

  final List<ChatMessageView> initial;

  @override
  Future<ChatState> build() async => ChatState(messages: initial);

  void publish(List<ChatMessageView> messages) =>
      state = AsyncData(ChatState(messages: messages));
}

List<ChatMessageView> _messages(String prefix, int from, int to) => [
  for (var i = from; i < to; i++)
    ChatMessageView(
      id: '$prefix$i',
      role: i.isEven ? MessageRole.user : MessageRole.assistant,
      status: MessageStatus.success,
      text: '$prefix$i',
      blocks: [
        MessageBlock.mainText(
          id: 'b-$prefix$i',
          messageId: '$prefix$i',
          status: MessageBlockStatus.success,
          createdAt: DateTime(2026),
          content: '$prefix$i',
        ),
      ],
    ),
];

void main() {
  late _Chat chat;
  late ValueNotifier<bool> selecting;

  Future<ScrollPosition> open(
    WidgetTester tester,
    List<ChatMessageView> messages,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    chat = _Chat(messages);
    selecting = ValueNotifier(false);
    addTearDown(selecting.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWith((ref) => db),
          debugChatSeedProvider.overrideWith((ref) async {}),
          chatControllerProvider.overrideWith(() => chat),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: selecting,
              builder: (_, value, _) => ChatMessageList(isSelecting: value),
            ),
          ),
        ),
      ),
    );
    await _settle(tester);
    return tester
        .widget<Scrollable>(
          find.byWidgetPredicate(
            (w) =>
                w is Scrollable && w.controller is AutoFollowScrollController,
          ),
        )
        .controller!
        .position;
  }

  testWidgets('停在底部时切到更长的分支，分叉点留在原处', (tester) async {
    final shared = _messages('m', 0, 20);
    final position = await open(tester, [...shared, ..._messages('b', 20, 22)]);
    expect(position.extentAfter, closeTo(0, 1));
    final top = _topOf(tester, 'm19');

    chat.publish([...shared, ..._messages('c', 20, 60)]);
    await _settle(tester);
    expect(_topOf(tester, 'm19'), closeTo(top, 1));
    expect(position.extentAfter, greaterThan(500));
  });

  testWidgets('往上翻过之后切到更长的分支，不跳到底部', (tester) async {
    final shared = _messages('m', 0, 20);
    final position = await open(tester, [...shared, ..._messages('b', 20, 30)]);
    position.pointerScroll(-900);
    await _settle(tester);
    final before = _visibleRow(tester);
    expect(before.id, startsWith('m'));

    chat.publish([...shared, ..._messages('c', 20, 60)]);
    await _settle(tester);
    final after = _visibleRow(tester);
    expect(after.id, before.id);
    expect(after.top, closeTo(before.top, 1));
  });

  testWidgets('分叉点不在屏幕上时，切分支回到新分支底部', (tester) async {
    final shared = _messages('m', 0, 5);
    final position = await open(tester, [...shared, ..._messages('b', 5, 40)]);
    position.pointerScroll(-500);
    await _settle(tester);
    chat.publish([...shared, ..._messages('c', 5, 60)]);
    await _settle(tester);
    expect(position.extentAfter, closeTo(0, 1));
    expect(find.text('c59'), findsOneWidget);
  });

  testWidgets('切到很短的分支时不会只剩加载圈', (tester) async {
    final shared = _messages('m', 0, 5);
    final position = await open(tester, [...shared, ..._messages('b', 5, 100)]);
    chat.publish(shared);
    await _settle(tester);
    expect(find.text('m4'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(position.extentAfter, closeTo(0, 1));
  });

  testWidgets('删掉还没显示的历史消息，正在看的消息不动', (tester) async {
    final all = _messages('m', 0, 100);
    final position = await open(tester, all);
    position.pointerScroll(-900);
    await _settle(tester);
    final before = _visibleRow(tester);
    chat.publish(all.sublist(2));
    await _settle(tester);
    final after = _visibleRow(tester);
    expect(after.id, before.id);
    expect(after.top, closeTo(before.top, 1));
  });

  testWidgets('删掉第一条消息不跳到底部', (tester) async {
    final all = _messages('m', 0, 24);
    final position = await open(tester, all);
    for (var i = 0; i < 10 && position.pixels > 0; i++) {
      position.pointerScroll(-position.pixels);
      await _settle(tester);
    }
    expect(position.pixels, 0);

    chat.publish(all.sublist(1));
    await _settle(tester);
    expect(position.pixels, 0);
    expect(position.extentAfter, greaterThan(200));
  });

  testWidgets('发送新消息和切换话题仍然回到底部', (tester) async {
    final all = _messages('m', 0, 24);
    final position = await open(tester, all);
    position.pointerScroll(-600);
    await _settle(tester);
    expect(position.extentAfter, greaterThan(200));

    chat.publish([...all, ..._messages('m', 24, 26)]);
    await _settle(tester);
    expect(position.extentAfter, closeTo(0, 1));

    position.pointerScroll(-600);
    await _settle(tester);
    chat.publish(_messages('x', 0, 40));
    await _settle(tester);
    expect(position.extentAfter, closeTo(0, 1));
  });

  testWidgets('长对话里进出多选，正在看的消息不动', (tester) async {
    final position = await open(tester, _messages('m', 0, 100));
    position.pointerScroll(-900);
    await _settle(tester);
    final before = _visibleRow(tester);

    for (final value in [true, false]) {
      selecting.value = value;
      await _settle(tester);
      final after = _visibleRow(tester);
      expect(after.id, before.id, reason: 'selecting=$value');
      expect(after.top, closeTo(before.top, 1), reason: 'selecting=$value');
    }
  });

  testWidgets('多选时往上翻能看到更早的消息，退出后停在那里', (tester) async {
    final position = await open(tester, _messages('m', 0, 100));
    selecting.value = true;
    await _settle(tester);
    for (var i = 0; i < 60; i++) {
      position.pointerScroll(-400);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await _settle(tester);
    final before = _visibleRow(tester);
    expect(int.parse(before.id.substring(1)), lessThan(20));

    selecting.value = false;
    await _settle(tester);
    expect(_visibleRow(tester).id, before.id);
  });
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

double _topOf(WidgetTester tester, String id) => tester
    .getTopLeft(
      find.byWidgetPredicate(
        (w) => w is KeepAliveItem && w.key == ValueKey(id),
      ),
    )
    .dy;

({String id, double top}) _visibleRow(WidgetTester tester) {
  for (final element in find.byType(KeepAliveItem).evaluate()) {
    final rect = tester.getRect(find.byElementPredicate((e) => e == element));
    if (rect.contains(const Offset(200, 300))) {
      return (
        id: (element.widget.key! as ValueKey<String>).value,
        top: rect.top,
      );
    }
  }
  throw StateError('No message at y=300');
}
