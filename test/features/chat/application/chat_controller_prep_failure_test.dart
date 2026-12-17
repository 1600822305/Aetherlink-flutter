import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/app/di/model_access.dart';
import 'package:aetherlink_flutter/core/database/app_database.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_controller.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_providers.dart';
import 'package:aetherlink_flutter/features/chat/data/repositories/chat_repository_impl.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/chat_error.dart';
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
import 'package:aetherlink_flutter/shared/domain/assistant.dart';
import 'package:aetherlink_flutter/shared/domain/model.dart';
import 'package:aetherlink_flutter/shared/domain/model_provider.dart';
import 'package:aetherlink_flutter/shared/domain/topic.dart';

/// 请求准备阶段（MCP 配置 / 正则规则 / 世界书 / 系统提示词都会查助手）抛异常
/// 的仓库：打开 [failAssistantLookup] 后 `getAssistant` 直接抛。
class _PrepFailingRepo extends ChatRepositoryImpl {
  _PrepFailingRepo(super.db);

  bool failAssistantLookup = false;

  @override
  Future<Assistant?> getAssistant(String id) async {
    if (failAssistantLookup) throw StateError('prep boom');
    return super.getAssistant(id);
  }
}

class _OkGateway implements LlmGateway {
  int calls = 0;

  @override
  Stream<LlmStreamChunk> streamChat(
    LlmChatRequest request, {
    LlmCancelToken? cancelToken,
  }) async* {
    calls++;
    yield const LlmStreamChunk.textDelta('recovered');
    yield const LlmStreamChunk.done();
  }
}

class _Factory implements LlmGatewayFactory {
  _Factory(this.gateway);

  final LlmGateway gateway;

  @override
  LlmGateway forModel(Model model) => gateway;
}

const _current = CurrentModel(
  provider: ModelProvider(
    id: 'p1',
    name: 'Test',
    avatar: 'T',
    color: '#000000',
    apiKey: 'sk-test',
    baseUrl: 'https://example.test',
    providerType: 'openai',
  ),
  model: Model(id: 'gpt-test', name: 'GPT Test', provider: 'Test'),
);

Future<Topic> _seed(ChatRepositoryImpl repo) async {
  final at = DateTime.utc(2026, 12, 17);
  const userId = 'msg-user';
  const assistantId = 'msg-assistant';
  final topic = Topic(
    id: 'topic-1',
    assistantId: 'default-assistant',
    name: 't',
    createdAt: at,
    updatedAt: at,
    messageIds: const [userId, assistantId],
    activeNodeId: assistantId,
  );
  await repo.saveTopic(topic);
  await repo.saveMessage(
    Message(
      id: userId,
      role: MessageRole.user,
      assistantId: topic.assistantId,
      topicId: topic.id,
      createdAt: at,
      status: MessageStatus.success,
      blocks: const ['block-user'],
    ),
  );
  await repo.saveMessageBlock(
    MessageBlock.mainText(
      id: 'block-user',
      messageId: userId,
      status: MessageBlockStatus.success,
      createdAt: at,
      content: 'hello',
    ),
  );
  await repo.saveMessage(
    Message(
      id: assistantId,
      role: MessageRole.assistant,
      assistantId: topic.assistantId,
      topicId: topic.id,
      parentId: userId,
      createdAt: at.add(const Duration(microseconds: 1)),
      status: MessageStatus.success,
      model: _current.model,
      askId: userId,
      blocks: const ['block-assistant'],
    ),
  );
  await repo.saveMessageBlock(
    MessageBlock.mainText(
      id: 'block-assistant',
      messageId: assistantId,
      status: MessageBlockStatus.success,
      createdAt: at,
      content: 'first reply',
    ),
  );
  return topic;
}

ProviderContainer _container(
  _PrepFailingRepo repo,
  LlmGateway gateway,
  Topic topic,
) {
  final container = ProviderContainer(
    overrides: [
      chatRepositoryProvider.overrideWithValue(repo),
      llmGatewayFactoryProvider.overrideWithValue(_Factory(gateway)),
      currentTopicProvider.overrideWith((ref) async => topic),
      appCurrentModelProvider.overrideWith((ref) async => _current),
      appModelProvidersProvider.overrideWith(
        (ref) async => <ModelProvider>[_current.provider],
      ),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

void main() {
  late AppDatabase db;
  late _PrepFailingRepo repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = _PrepFailingRepo(db);
  });

  tearDown(() async {
    await db.close();
  });

  Future<ErrorBlock> errorBlockOf(String messageId) async {
    final blocks = await repo.getMessageBlocksByMessageId(messageId);
    return blocks.whereType<ErrorBlock>().single;
  }

  test('regenerate: 请求准备阶段抛异常 → 落成错误消息、不卡在生成中，且能再次重新生成', () async {
    final topic = await _seed(repo);
    final gateway = _OkGateway();
    final container = _container(repo, gateway, topic);
    await container.read(chatControllerProvider.future);
    final controller = container.read(chatControllerProvider.notifier);

    repo.failAssistantLookup = true;
    await controller.regenerate('msg-assistant');

    final failed = container.read(chatControllerProvider).requireValue;
    expect(failed.isStreaming, isFalse, reason: '不能一直停在生成中');
    final view = failed.messages.firstWhere((m) => m.id == 'msg-assistant');
    expect(view.status, MessageStatus.error);
    expect(view.errorText, contains('prep boom'));
    expect(gateway.calls, 0, reason: '准备阶段失败，请求根本没发出');

    final message = await repo.getMessage('msg-assistant');
    expect(message!.status, MessageStatus.error);
    final error = ChatError.fromBlock(await errorBlockOf('msg-assistant'));
    expect(error.phase, ChatErrorPhase.request);
    expect(error.type, 'StateError');
    expect(error.providerId, 'p1');
    expect(error.modelId, 'gpt-test');
    expect(error.stackTrace, isNotNull);

    // 恢复后可以继续重新生成：之前的写法这里会因为 isStreaming 直接 return。
    repo.failAssistantLookup = false;
    await controller.regenerate('msg-assistant');
    final recovered = container.read(chatControllerProvider).requireValue;
    expect(recovered.isStreaming, isFalse);
    expect(
      recovered.messages.firstWhere((m) => m.id == 'msg-assistant').text,
      'recovered',
    );
    expect(gateway.calls, 1);
  });

  test('send: 请求准备阶段抛异常 → 用户消息保留、助手消息为错误、不卡在生成中', () async {
    final topic = await _seed(repo);
    final gateway = _OkGateway();
    final container = _container(repo, gateway, topic);
    await container.read(chatControllerProvider.future);
    final controller = container.read(chatControllerProvider.notifier);

    repo.failAssistantLookup = true;
    await controller.send('second question');

    final failed = container.read(chatControllerProvider).requireValue;
    expect(failed.isStreaming, isFalse);
    expect(failed.messages.map((m) => m.role).toList(), [
      MessageRole.user,
      MessageRole.assistant,
      MessageRole.user,
      MessageRole.assistant,
    ]);
    expect(failed.messages[2].text, 'second question');
    expect(failed.messages.last.status, MessageStatus.error);
    expect(failed.messages.last.errorText, contains('prep boom'));
    expect(gateway.calls, 0);

    // 再发一条：之前会因为 isStreaming 直接 return，输入框看起来「没反应」。
    repo.failAssistantLookup = false;
    await controller.send('third question');
    final recovered = container.read(chatControllerProvider).requireValue;
    expect(recovered.isStreaming, isFalse);
    expect(recovered.messages.last.text, 'recovered');
    expect(recovered.messages.last.status, MessageStatus.success);
    expect(gateway.calls, 1);
  });

  test('流式阶段的失败仍走原来的错误处理，并带上请求摘要', () async {
    final topic = await _seed(repo);
    final container = _container(repo, _ThrowingGateway(), topic);
    await container.read(chatControllerProvider.future);

    await container
        .read(chatControllerProvider.notifier)
        .regenerate('msg-assistant');

    final state = container.read(chatControllerProvider).requireValue;
    expect(state.isStreaming, isFalse);
    final error = ChatError.fromBlock(await errorBlockOf('msg-assistant'));
    expect(error.message, contains('stream boom'));
    expect(error.requestSummary, isNotNull);
    expect(error.requestSummary, contains('消息 1 条'));
    expect(error.toReport(), contains('### 请求摘要（不含对话原文）'));
    expect(error.requestSummary, isNot(contains('hello')));
  });
}

class _ThrowingGateway implements LlmGateway {
  @override
  Stream<LlmStreamChunk> streamChat(
    LlmChatRequest request, {
    LlmCancelToken? cancelToken,
  }) async* {
    throw StateError('stream boom');
  }
}
