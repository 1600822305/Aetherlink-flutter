import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/app/di/model_access.dart';
import 'package:aetherlink_flutter/core/database/app_database.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_controller.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_providers.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_state.dart';
import 'package:aetherlink_flutter/features/chat/application/sidebar_controllers.dart';
import 'package:aetherlink_flutter/features/chat/data/repositories/chat_repository_impl.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_block.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_block_status.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_role.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_status.dart';
import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_cancel_token.dart';
import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_chat_request.dart';
import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_gateway.dart';
import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_gateway_factory.dart';
import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_stream_chunk.dart';
import 'package:aetherlink_flutter/features/models/domain/current_model.dart';
import 'package:aetherlink_flutter/shared/domain/model.dart';
import 'package:aetherlink_flutter/shared/domain/model_provider.dart';
import 'package:aetherlink_flutter/shared/domain/topic.dart';

class _Gateway implements LlmGateway, LlmGatewayFactory {
  @override
  LlmGateway forModel(Model model) => this;

  @override
  Stream<LlmStreamChunk> streamChat(
    LlmChatRequest request, {
    LlmCancelToken? cancelToken,
  }) async* {
    yield const LlmStreamChunk.textDelta('reply');
    yield const LlmStreamChunk.done();
  }
}

const _provider = ModelProvider(
  id: 'p',
  name: 'P',
  avatar: 'P',
  color: '#000000',
  apiKey: 'sk',
  baseUrl: 'https://example.test',
  providerType: 'openai',
);

void main() {
  late AppDatabase db;
  late ChatRepositoryImpl repo;
  late ProviderContainer container;
  final start = DateTime.utc(2026, 12, 27);

  Future<void> save(
    String id,
    MessageRole role,
    int second, {
    String? parent,
    String? askId,
  }) async {
    await repo.saveMessageBlock(
      MessageBlock.mainText(
        id: 'b-$id',
        messageId: id,
        status: MessageBlockStatus.success,
        createdAt: start,
        content: 'text $id',
      ),
    );
    await repo.saveMessage(
      Message(
        id: id,
        role: role,
        assistantId: 'default-assistant',
        topicId: 't',
        createdAt: start.add(Duration(seconds: second)),
        status: MessageStatus.success,
        parentId: parent,
        askId: askId,
        blocks: ['b-$id'],
      ),
    );
  }

  /// u1 → a1 → {u2 → a2, u3 → a3}，当前在 u3 这条分支上。
  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = ChatRepositoryImpl(db);
    final topic = Topic(
      id: 't',
      assistantId: 'default-assistant',
      name: 'T',
      createdAt: start,
      updatedAt: start,
    );
    await repo.saveTopic(topic);
    await save('u1', MessageRole.user, 1);
    await save('a1', MessageRole.assistant, 2, askId: 'u1');
    await save('u2', MessageRole.user, 3);
    await save('a2', MessageRole.assistant, 4, askId: 'u2');
    await repo.setActiveNode('t', 'a1');
    await save('u3', MessageRole.user, 5);
    await save('a3', MessageRole.assistant, 6, askId: 'u3');

    container = ProviderContainer(
      overrides: [
        chatRepositoryProvider.overrideWithValue(repo),
        llmGatewayFactoryProvider.overrideWithValue(_Gateway()),
        currentTopicProvider.overrideWith((ref) async => topic),
        appCurrentModelProvider.overrideWith(
          (ref) async => const CurrentModel(
            provider: _provider,
            model: Model(id: 'm', name: 'M', provider: 'p', isDefault: true),
          ),
        ),
        appModelProvidersProvider.overrideWith(
          (ref) async => const [_provider],
        ),
      ],
    );
    container.listen(chatControllerProvider, (_, _) {});
    await container.read(chatControllerProvider.future);
  });

  tearDown(() async {
    // 回合收尾（预览、标题等）是后台任务，等它们写完再关库。
    await Future<void>.delayed(const Duration(milliseconds: 200));
    container.dispose();
    await db.close();
  });

  ChatController chat() => container.read(chatControllerProvider.notifier);
  List<ChatMessageView> views() =>
      container.read(chatControllerProvider).requireValue.messages;
  ChatMessageView view(String id) => views().firstWhere((m) => m.id == id);

  test('编辑消息后分支切换数据还在', () async {
    expect(view('u3').branchSiblingIds, ['u2', 'u3']);
    await chat().editMessageText('u3', {'b-u3': 'edited'});
    expect(view('u3').text, 'edited');
    expect(view('u3').branchSiblingIds, ['u2', 'u3']);
  });

  test('重新生成有兄弟分支的回复后，切换数据还在', () async {
    await save('a3b', MessageRole.assistant, 7, parent: 'u3', askId: 'u3');
    container.read(chatRefreshProvider.notifier).bump();
    await container.read(currentTopicProvider.future);
    await container.read(chatControllerProvider.future);
    expect(view('a3').branchSiblingIds, ['a3', 'a3b']);

    await chat().regenerate('a3');
    expect(view('a3').text, 'reply');
    expect(view('a3').branchSiblingIds, ['a3', 'a3b']);
  });

  test('从中间分叉发送，新消息立刻带上切换数据', () async {
    await chat().switchToBranch('a1');
    await container.read(chatControllerProvider.future);
    expect(views().map((m) => m.id), ['u1', 'a1']);

    await chat().send('third branch');
    final sent = views()[2];
    expect(sent.text, 'third branch');
    expect(sent.branchSiblingIds, ['u2', 'u3', sent.id]);
  });

  test('没有分叉的消息不带切换数据', () async {
    await chat().send('next');
    expect(views()[4].text, 'next');
    expect(views()[4].branchSiblingIds, isEmpty);
    await chat().editMessageText('u1', {'b-u1': 'edited'});
    expect(view('u1').branchSiblingIds, isEmpty);
  });
}
