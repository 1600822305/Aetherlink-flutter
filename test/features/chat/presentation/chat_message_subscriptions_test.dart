import 'dart:collection';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/chat/application/chat_controller.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_state.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_token_usage.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_block.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_block_status.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_role.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_status.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/usage.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/token_display.dart';

class _History extends ListBase<ChatMessageView> {
  _History(this.items);

  final List<ChatMessageView> items;
  int reads = 0;

  @override
  int get length => items.length;
  @override
  set length(int value) => throw UnsupportedError('immutable');
  @override
  void operator []=(int index, ChatMessageView value) =>
      throw UnsupportedError('immutable');
  @override
  ChatMessageView operator [](int index) {
    reads++;
    return items[index];
  }
}

class _Chat extends ChatController {
  @override
  Future<ChatState> build() async => const ChatState();

  void publish(List<ChatMessageView> messages) =>
      state = AsyncData(ChatState(messages: messages));
}

const _reply = ChatMessageView(
  id: 'a',
  role: MessageRole.assistant,
  status: MessageStatus.success,
  text: '你好',
);

void main() {
  test('30 selectors share one index for the same 1000 messages', () {
    final history = _History(
      List.generate(1000, (i) => _reply.copyWith(id: 'm$i')),
    );
    final snapshot = ChatState(messages: history);
    for (var i = 0; i < 30; i++) {
      expect(AsyncData(snapshot).messageById('m$i'), same(history.items[i]));
    }
    expect(history.reads, 1000);
  });

  test(
    'message edits, reorder and removal do not invalidate older snapshots',
    () {
      final other = _reply.copyWith(id: 'b');
      final old = AsyncData(ChatState(messages: [_reply, other]));
      expect(old.messageById('a'), same(_reply));
      final edited = _reply.copyWith(text: '更新后的正文');
      final added = _reply.copyWith(id: 'c');
      final latest = AsyncData(ChatState(messages: [added, edited]));
      expect(latest.messageById('a'), same(edited));
      expect(latest.messageById('b'), isNull);
      expect(latest.messageById('c'), same(added));
      expect(old.messageById('a'), same(_reply));
      expect(old.messageById('b'), same(other));
      expect(old.messageById('c'), isNull);
      expect(const AsyncLoading<ChatState>().messageById('a'), isNull);
      expect(const AsyncData(ChatState()).messageById('a'), isNull);
    },
  );

  testWidgets(
    'many chips share one history calculation and keep individual counts',
    (tester) async {
      final history = _History(
        List.generate(1000, (i) => _reply.copyWith(id: 'm$i')),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            chatControllerProvider.overrideWithBuild(
              (ref, notifier) => ChatState(messages: history),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  for (final view in history.items.take(12))
                    TokenDisplay(view: view),
                ],
              ),
            ),
          ),
        ),
      );
      expect(find.text('2K/2'), findsNWidgets(12));
      // 一次反向查找用量，一次回退估算。标签数量不影响扫描次数。
      expect(history.reads, lessThanOrEqualTo(2000));
      await tester.tap(find.text('2K/2').first);
      await tester.pump();
      expect(find.text('2,000'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      expect(history.reads, lessThanOrEqualTo(2000));
    },
  );

  test(
    'usage arrival, injections, edits and topic switches use the right snapshot',
    () async {
      final chat = _Chat();
      final container = ProviderContainer(
        overrides: [chatControllerProvider.overrideWith(() => chat)],
      );
      addTearDown(container.dispose);
      final total = container.listen(chatTokenTotalProvider, (_, _) {});
      expect(total.read(), 0);
      await container.read(chatControllerProvider.future);
      const usage = Usage(
        promptTokens: 10,
        completionTokens: 3,
        totalTokens: 14,
      );
      final user = _reply.copyWith(
        id: 'u',
        role: MessageRole.user,
        text: 'abcd',
        usage: usage,
        blocks: [
          MessageBlock.worldBookInjection(
            id: 'b',
            messageId: 'u',
            status: MessageBlockStatus.success,
            createdAt: DateTime(2026),
            count: 1,
            estimatedTokens: 5,
          ),
        ],
      );
      chat.publish([user, _reply]);
      expect(total.read(), 8);
      expect(currentMessageTokens(user), 14);
      expect(currentMessageTokens(user.copyWith(usage: null)), 6);
      final edited = _reply.copyWith(text: '你好世界');
      chat.publish([user, edited]);
      expect(total.read(), 10);
      final reported = edited.copyWith(usage: usage);
      chat.publish([user, reported]);
      expect(total.read(), 13);
      expect(currentMessageTokens(reported), 14);
      chat.publish([
        reported,
        user,
        _reply.copyWith(id: 'new', usage: usage.copyWith(promptTokens: 25)),
      ]);
      expect(total.read(), 28);
      chat.publish([_reply]);
      expect(total.read(), 2);
      chat.publish([]);
      expect(total.read(), 0);
    },
  );
}
