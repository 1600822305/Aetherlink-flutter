import 'dart:math' as math;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/app/di/model_access.dart';
import 'package:aetherlink_flutter/core/database/app_database.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_controller.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_providers.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_state.dart';
import 'package:aetherlink_flutter/features/chat/application/message_selection_controller.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_block.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_block_status.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_role.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_status.dart';
import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_cancel_token.dart';
import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_chat_request.dart';
import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_gateway.dart';
import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_gateway_factory.dart';
import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_stream_chunk.dart';
import 'package:aetherlink_flutter/features/chat/presentation/mobile/chat_page/chat_page.dart';
import 'package:aetherlink_flutter/features/chat/presentation/mobile/chat_page/message_list_view.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/blocks/media_blocks.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/blocks/text_blocks.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/chat_message_bubble.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/plain_style_message.dart';
import 'package:aetherlink_flutter/features/models/domain/current_model.dart';
import 'package:aetherlink_flutter/shared/domain/api_key_config.dart';
import 'package:aetherlink_flutter/shared/domain/model.dart';
import 'package:aetherlink_flutter/shared/domain/model_provider.dart';
import 'package:aetherlink_flutter/shared/widgets/auto_scroll_controller.dart';

class _Gateway implements LlmGateway {
  int requests = 0;

  @override
  Stream<LlmStreamChunk> streamChat(
    LlmChatRequest request, {
    LlmCancelToken? cancelToken,
  }) async* {
    requests++;
    yield const LlmStreamChunk.textDelta('ok');
    yield const LlmStreamChunk.done();
  }
}

class _Factory implements LlmGatewayFactory {
  _Factory(this.gateway);

  final LlmGateway gateway;

  @override
  LlmGateway forModel(Model model) => gateway;
}

class _TruncatedController extends ChatController {
  @override
  Future<ChatState> build() async => ChatState(
    messages: [_message('m1', MessageRole.assistant, 'half an answer')],
  );

  @override
  String? get truncatedMessageId => 'm1';
}

ChatMessageView _message(String id, MessageRole role, String text) =>
    ChatMessageView(
      id: id,
      role: role,
      status: MessageStatus.success,
      text: text,
      blocks: [
        MessageBlock.mainText(
          id: 'b-$id',
          messageId: id,
          status: MessageBlockStatus.success,
          createdAt: DateTime(2026),
          content: text,
        ),
      ],
    );

CurrentModel _model({
  String? apiKey,
  String baseUrl = 'https://example.test',
  List<ApiKeyConfig>? pool,
}) => CurrentModel(
  provider: ModelProvider(
    id: 'p',
    name: 'P',
    avatar: 'P',
    color: '#000000',
    apiKey: apiKey,
    apiKeys: pool,
    baseUrl: baseUrl,
    providerType: 'openai',
  ),
  model: const Model(id: 'm', name: 'M', provider: 'p', isDefault: true),
);

void main() {
  Future<_Gateway> openChat(WidgetTester tester, CurrentModel model) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final gateway = _Gateway();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWith((ref) => db),
          debugChatSeedProvider.overrideWith((ref) async {}),
          appCurrentModelProvider.overrideWith((ref) async => model),
          appModelProvidersProvider.overrideWith((ref) async => const []),
          llmGatewayFactoryProvider.overrideWithValue(_Factory(gateway)),
        ],
        child: const MaterialApp(home: ChatPage()),
      ),
    );
    await tester.pumpAndSettle();
    return gateway;
  }

  Future<void> tapSend(WidgetTester tester) async {
    await tester.enterText(find.byType(TextField), '你好');
    await tester.pump();
    await tester.tap(
      find.byWidgetPredicate((w) => w is IconButton && w.tooltip == '发送消息'),
    );
    await tester.pump();
  }

  group('发送按钮的模型就绪判断', () {
    testWidgets('只配了多 Key 池也能发送', (tester) async {
      final gateway = await openChat(
        tester,
        _model(
          pool: const [
            ApiKeyConfig(id: 'k', key: 'sk-pool', createdAt: 0, updatedAt: 0),
          ],
        ),
      );
      await tapSend(tester);
      expect(find.text('请先配置模型'), findsNothing);
      await tester.pumpAndSettle();
      expect(gateway.requests, greaterThan(0));
    });

    testWidgets('远端供应商没有任何 Key 时仍然提示配置', (tester) async {
      final gateway = await openChat(tester, _model());
      await tapSend(tester);
      expect(find.text('请先配置模型'), findsOneWidget);
      expect(gateway.requests, 0);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
    });
  });

  testWidgets('进入再退出多选，输入框里的草稿还在', (tester) async {
    await openChat(tester, _model(apiKey: 'sk'));
    await tester.enterText(find.byType(TextField), '没写完的草稿');
    await tester.pump();
    final selection = ProviderScope.containerOf(
      tester.element(find.byType(ChatPage)),
    ).read(messageSelectionProvider.notifier);
    selection.enterSelectionMode(
      anchorIndex: 0,
      messages: [_message('u', MessageRole.user, 'hi')],
    );
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(tester.testTextInput.isVisible, isFalse);

    selection.exitSelectionMode();
    await tester.pumpAndSettle();
    expect(find.text('没写完的草稿'), findsOneWidget);
  });

  for (final plain in [false, true]) {
    testWidgets('${plain ? '简洁' : '气泡'}样式下被截断的回复可以继续生成', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWith((ref) => db),
            debugChatSeedProvider.overrideWith((ref) async {}),
            chatControllerProvider.overrideWith(_TruncatedController.new),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: plain
                    ? const PlainStyleMessage(messageId: 'm1')
                    : const ChatMessageBubble(messageId: 'm1'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('继续生成'), findsOneWidget);
    });
  }

  group('错误提示', () {
    Future<void> showError(WidgetTester tester, String message) =>
        tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ErrorBlockView(
                block: ErrorBlock(
                  id: 'e',
                  messageId: 'm',
                  status: MessageBlockStatus.error,
                  createdAt: DateTime(2026),
                  content: '',
                  message: message,
                ),
              ),
            ),
          ),
        );

    for (final raw in [
      'maximum context length is 40000 tokens',
      'max_tokens must be less than 500',
      'request id 8429501 was rejected',
    ]) {
      testWidgets('正文里的数字不当成状态码：$raw', (tester) async {
        await showError(tester, raw);
        expect(find.text(raw), findsOneWidget);
      });
    }

    for (final (raw, friendly) in [
      ('HTTP 429 Too Many Requests', '请求过于频繁，请稍后再试（429）'),
      ('Error code: 401 - invalid key', '身份验证失败，请检查 API 密钥（401）'),
      ('bad response with status code of 503', '服务暂时不可用（503）'),
      ('500 Internal Server Error', '服务器内部错误（500）'),
      ('{"error":{"code":429,"message":"slow"}}', '请求过于频繁，请稍后再试（429）'),
    ]) {
      testWidgets('真正的状态码仍显示友好提示：$raw', (tester) async {
        await showError(tester, raw);
        expect(find.text(friendly), findsOneWidget);
      });
    }
  });

  testWidgets('列表重建时看过的消息不跟着重建', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final reserve = ValueNotifier<double>(0);
    addTearDown(reserve.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWith((ref) => db),
          debugChatSeedProvider.overrideWith((ref) async {}),
          chatControllerProvider.overrideWithBuild(
            (ref, notifier) => ChatState(
              messages: [
                for (var i = 0; i < 60; i++)
                  _message(
                    'm$i',
                    i.isEven ? MessageRole.user : MessageRole.assistant,
                    'message $i\n\n- **one**\n- `two`\n\n' * 6,
                  ),
              ],
            ),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: reserve,
              builder: (_, value, _) => ChatMessageList(bottomReserve: value),
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 30));
    }
    final position = tester
        .widget<Scrollable>(
          find.byWidgetPredicate(
            (w) =>
                w is Scrollable && w.controller is AutoFollowScrollController,
          ),
        )
        .controller!
        .position;
    Map<String, ChatMessageBubble> bubbles() => {
      for (final w in tester.widgetList<ChatMessageBubble>(
        find.byType(ChatMessageBubble, skipOffstage: false),
      ))
        w.messageId: w,
    };
    // 停在离顶部 100px 处，让列表一页页补出更早的消息，直到翻到第一条。
    for (var i = 0; i < 1500; i++) {
      if (i % 20 == 0 && bubbles().containsKey('m0')) break;
      position.pointerScroll(
        math.max(100, position.pixels - 600) - position.pixels,
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    final before = bubbles();
    expect(before, hasLength(60));
    reserve.value = 200;
    await tester.pump();
    final after = bubbles();
    expect(
      after.keys.where((id) => !identical(before[id], after[id])),
      isEmpty,
    );
  });

  testWidgets('内嵌图片按屏幕宽度解码，不按原图尺寸', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ImageBlockView(
            block: ImageBlock(
              id: 'img',
              messageId: 'm',
              status: MessageBlockStatus.success,
              createdAt: DateTime(2026),
              url: '',
              mimeType: 'image/png',
              base64Data:
                  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
            ),
          ),
        ),
      ),
    );
    expect(tester.widget<Image>(find.byType(Image)).image, isA<ResizeImage>());
  });
}
