import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/app/di/model_access.dart';
import 'package:aetherlink_flutter/app/di/top_toolbar_access.dart';
import 'package:aetherlink_flutter/core/database/app_database.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_controller.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_providers.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_state.dart';
import 'package:aetherlink_flutter/features/chat/application/sidebar_controllers.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_role.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_status.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/top_bar/chat_top_bar.dart';
import 'package:aetherlink_flutter/shared/domain/assistant.dart';
import 'package:aetherlink_flutter/shared/domain/top_toolbar_settings.dart';

class _Chat extends ChatController {
  @override
  Future<ChatState> build() async => const ChatState();

  void publish(String text, {bool streaming = true}) => state = AsyncData(
    ChatState(
      isStreaming: streaming,
      messages: [
        ChatMessageView(
          id: 'm',
          role: MessageRole.assistant,
          status: MessageStatus.streaming,
          text: text,
        ),
      ],
    ),
  );
}

void main() {
  testWidgets('回复逐字更新时顶栏不重建，开始和结束时才更新', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final chat = _Chat();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWith((ref) => db),
          debugChatSeedProvider.overrideWith((ref) async {}),
          appCurrentModelProvider.overrideWith((ref) async => null),
          appModelProvidersProvider.overrideWith((ref) async => const []),
          chatControllerProvider.overrideWith(() => chat),
          currentAssistantProvider.overrideWithValue(
            const Assistant(id: 'a', name: '助手'),
          ),
          appTopToolbarSettingsProvider.overrideWithValue(
            const TopToolbarSettings(
              positions: [
                TopToolbarComponentPosition(
                  component: TopToolbarComponent.newTopicButton,
                  x: 40,
                  y: 50,
                ),
                TopToolbarComponentPosition(
                  component: TopToolbarComponent.condenseButton,
                  x: 60,
                  y: 50,
                ),
              ],
            ),
          ),
        ],
        child: const MaterialApp(home: Scaffold(appBar: ChatTopBar())),
      ),
    );
    await tester.pumpAndSettle();
    AppBar bar() => tester.widget<AppBar>(find.byType(AppBar));

    final idle = bar();
    chat.publish('一');
    await tester.pump();
    final streaming = bar();
    expect(streaming, isNot(same(idle)));
    for (final text in ['一二', '一二三', '一二三四']) {
      chat.publish(text);
      await tester.pump();
      expect(bar(), same(streaming));
    }
    chat.publish('一二三四', streaming: false);
    await tester.pump();
    expect(bar(), isNot(same(streaming)));
  });
}
