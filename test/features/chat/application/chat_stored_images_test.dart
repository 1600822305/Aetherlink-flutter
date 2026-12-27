import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/app/di/model_access.dart';
import 'package:aetherlink_flutter/core/database/app_database.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_controller.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_providers.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_state.dart';
import 'package:aetherlink_flutter/features/chat/data/repositories/chat_repository_impl.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_block.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_block_status.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_file_reference.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_role.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_status.dart';
import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_cancel_token.dart';
import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_chat_request.dart';
import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_gateway.dart';
import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_gateway_factory.dart';
import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_stream_chunk.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/blocks/media_blocks.dart';
import 'package:aetherlink_flutter/features/models/domain/current_model.dart';
import 'package:aetherlink_flutter/shared/domain/model.dart';
import 'package:aetherlink_flutter/shared/domain/model_provider.dart';
import 'package:aetherlink_flutter/shared/domain/topic.dart';

const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';

/// 能正常解码的 PNG，尾部补零凑到真实照片的大小，会走后台解码。
final String _bigPng =
    '${_png.substring(0, _png.length - 4)}ggAA${'AAAA' * 400000}';
final String _bigA = 'QUJD' * 50000;
final String _bigB = 'REVG' * 50000;

class _Gateway implements LlmGateway, LlmGatewayFactory {
  final requests = <LlmChatRequest>[];

  @override
  LlmGateway forModel(Model model) => this;

  @override
  Stream<LlmStreamChunk> streamChat(
    LlmChatRequest request, {
    LlmCancelToken? cancelToken,
  }) async* {
    requests.add(request);
    yield const LlmStreamChunk.textDelta('ok');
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
  final at = DateTime.utc(2026, 12, 27, 8, 30);

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = ChatRepositoryImpl(db);
  });
  tearDown(() => db.close());

  MessageBlock image(
    String id, {
    String messageId = 'm0',
    String url = '',
    String? data,
    String? fileData,
    Map<String, dynamic>? metadata,
  }) => MessageBlock.image(
    id: id,
    messageId: messageId,
    status: MessageBlockStatus.success,
    createdAt: at,
    updatedAt: at,
    metadata: metadata,
    url: url,
    mimeType: 'image/png',
    base64Data: data,
    width: 640,
    file: fileData == null
        ? null
        : MessageFileReference(
            id: 'f',
            name: 'a.png',
            originName: 'a.png',
            size: 1,
            mimeType: 'image/png',
            base64Data: fileData,
          ),
  );

  group('读取显示用的块', () {
    Future<List<MessageBlock>> display(List<MessageBlock> blocks) async {
      await repo.saveMessageBlocks(blocks);
      return (await repo.getDisplayBlocks(['m0']))['m0']!;
    }

    test('各种存法的大图都不带数据，其余信息保留，原图按编号能取回', () async {
      final blocks = [
        image('both', data: _bigA, fileData: 'data:image/png;base64,$_bigA'),
        image('file', fileData: 'data:image/png;base64,$_bigB'),
        image('url', url: 'data:image/png;base64,$_bigB'),
        image('http', url: 'https://example.test/a.png', data: _bigA),
        image(
          'meta',
          data: _bigB,
          metadata: {'note': r'含 "base64Data":" 和 \ 的说明', 'n': 1},
        ),
      ];
      final shown = (await display(blocks)).cast<ImageBlock>();
      expect(shown.map((b) => b.id), blocks.map((b) => b.id));
      for (final block in shown) {
        expect(block.base64Data, isNull, reason: block.id);
        expect(block.file, isNull, reason: block.id);
        expect(block.url.length, lessThan(10), reason: block.id);
        expect(block.isStored, isTrue, reason: block.id);
        expect(block.mimeType, 'image/png');
        expect(block.status, MessageBlockStatus.success);
        expect(block.createdAt, at);
        expect(block.messageId, 'm0');
      }
      expect(shown.last.metadata?['n'], 1);
      expect(await repo.getStoredImage('both'), _bigA);
      expect(await repo.getStoredImage('file'), _bigB);
      expect(await repo.getStoredImage('url'), _bigB);
      expect(await repo.getStoredImage('http'), _bigA);
      expect(await repo.getStoredImage('没有这个'), isNull);
    });

    test('小图和其他类型的大块原样返回', () async {
      final blocks = [
        image('small', data: _png),
        MessageBlock.mainText(
          id: 'text',
          messageId: 'm0',
          status: MessageBlockStatus.success,
          createdAt: at,
          content: '很长的正文 ' * 20000,
        ),
        MessageBlock.file(
          id: 'file',
          messageId: 'm0',
          status: MessageBlockStatus.success,
          createdAt: at,
          name: 'a.txt',
          url: '',
          mimeType: 'text/plain',
          file: MessageFileReference(
            id: 'f',
            name: 'a.txt',
            originName: 'a.txt',
            size: 1,
            mimeType: 'text/plain',
            base64Data: 'data:text/plain;base64,$_bigA',
          ),
        ),
      ];
      expect(await display(blocks), blocks);
    });

    test('认不出的写法整条读取，不丢信息', () async {
      final odd = image('odd', data: _bigA, metadata: {'base64Data': 'x'});
      expect(await display([odd]), [odd]);
    });
  });

  group('重新打开带图的话题', () {
    late _Gateway gateway;
    late ProviderContainer container;

    Future<void> seed() async {
      final topic = Topic(
        id: 't',
        assistantId: 'default-assistant',
        name: 'T',
        createdAt: at,
        updatedAt: at,
      );
      await repo.saveTopic(topic);
      for (final (i, blocks) in [
        [image('photo', data: _bigA, fileData: 'data:image/png;base64,$_bigA')],
        [image('drawn', messageId: 'm1', url: 'data:image/png;base64,$_bigB')],
      ].indexed) {
        await repo.saveMessageBlocks([
          MessageBlock.mainText(
            id: 'b$i',
            messageId: 'm$i',
            status: MessageBlockStatus.success,
            createdAt: at,
            content: 'text $i',
          ),
          ...blocks,
        ]);
        await repo.saveMessage(
          Message(
            id: 'm$i',
            role: i.isEven ? MessageRole.user : MessageRole.assistant,
            assistantId: 'default-assistant',
            topicId: 't',
            createdAt: at.add(Duration(seconds: i)),
            status: MessageStatus.success,
            askId: i.isEven ? null : 'm${i - 1}',
            blocks: ['b$i', for (final b in blocks) b.id],
          ),
        );
      }
      gateway = _Gateway();
      container = ProviderContainer(
        overrides: [
          chatRepositoryProvider.overrideWithValue(repo),
          llmGatewayFactoryProvider.overrideWithValue(gateway),
          currentTopicProvider.overrideWith((ref) async => topic),
          appCurrentModelProvider.overrideWith(
            (ref) async => const CurrentModel(
              provider: _provider,
              model: Model(
                id: 'gpt-4o',
                name: 'gpt-4o',
                provider: 'p',
                isDefault: true,
              ),
            ),
          ),
          appModelProvidersProvider.overrideWith(
            (ref) async => const [_provider],
          ),
        ],
      );
      container.listen(chatControllerProvider, (_, _) {});
      await container.read(chatControllerProvider.future);
    }

    tearDown(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      container.dispose();
    });

    List<ChatMessageView> views() =>
        container.read(chatControllerProvider).requireValue.messages;

    test('界面状态里没有图片数据，接着聊时历史图片照常发给模型', () async {
      await seed();
      for (final view in views()) {
        for (final block in view.blocks.whereType<ImageBlock>()) {
          expect(block.isStored, isTrue);
        }
      }
      await container.read(chatControllerProvider.notifier).send('继续');
      final sent = gateway.requests.first.messages;
      expect(sent.first.images?.single.base64Data, _bigA);
      expect(sent.first.images?.single.mimeType, 'image/png');
      // 生成的图片存在 url 里，以前就不随历史发送，保持不变。
      expect(sent[1].images, isNull);
    });

    test('编辑消息文字不会弄丢库里的原图', () async {
      await seed();
      final before = await repo.getMessageBlock('photo');
      await container.read(chatControllerProvider.notifier).editMessageText(
        'm0',
        {'b0': '改过的文字'},
      );
      expect(views().first.text, '改过的文字');
      expect(
        views().first.blocks.whereType<ImageBlock>().single.isStored,
        isTrue,
      );
      expect(await repo.getMessageBlock('photo'), before);
    });
  });

  group('显示', () {
    Future<void> pump(WidgetTester tester, ImageBlock block) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [chatRepositoryProvider.overrideWithValue(repo)],
          child: MaterialApp(
            home: Scaffold(body: ImageBlockView(block: block)),
          ),
        ),
      );
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
    }

    testWidgets('按编号从库里读出图片，按屏幕宽度解码', (tester) async {
      final stored = await tester.runAsync(() async {
        await repo.saveMessageBlocks([image('shown', data: _bigPng)]);
        return (await repo.getDisplayBlocks(['m0']))['m0']!.single;
      });
      await pump(tester, stored! as ImageBlock);
      final shown = tester.widget<Image>(find.byType(Image));
      expect(shown.image, isA<ResizeImage>());
      expect(tester.widget<RawImage>(find.byType(RawImage)).image, isNotNull);
      expect(find.text('图片加载失败'), findsNothing);
    });

    testWidgets('库里没有数据时显示加载失败', (tester) async {
      await pump(tester, image('missing') as ImageBlock);
      expect(find.text('图片加载失败'), findsOneWidget);
    });
  });
}
