import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor;
import 'package:drift/native.dart';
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
import 'package:aetherlink_flutter/features/chat/domain/entities/message_role.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_status.dart';
import 'package:aetherlink_flutter/shared/domain/topic.dart';

class _SelectCounter extends QueryInterceptor {
  final List<String> selects = [];

  int on(String table) => selects.where((s) => s.contains('"$table"')).length;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    selects.add(statement);
    return super.runSelect(executor, statement, args);
  }
}

void main() {
  late _SelectCounter counter;
  late AppDatabase db;
  late ChatRepositoryImpl repo;
  final start = DateTime.utc(2026, 12, 27);
  final topic = Topic(
    id: 't',
    assistantId: 'a',
    name: 'T',
    createdAt: start,
    updatedAt: start,
  );

  setUp(() async {
    counter = _SelectCounter();
    db = AppDatabase(NativeDatabase.memory().interceptWith(counter));
    repo = ChatRepositoryImpl(db);
    await repo.saveTopic(topic);
  });
  tearDown(() => db.close());

  Message message(
    int i, {
    MessageStatus status = MessageStatus.success,
    List<String>? blocks,
  }) => Message(
    id: 'm$i',
    role: i.isEven ? MessageRole.user : MessageRole.assistant,
    assistantId: 'a',
    topicId: 't',
    createdAt: start.add(Duration(seconds: i)),
    status: status,
    askId: i.isEven ? null : 'm${i - 1}',
    blocks: blocks ?? ['b$i'],
  );

  MessageBlock block(String id, String messageId, String content) =>
      MessageBlock.mainText(
        id: id,
        messageId: messageId,
        status: MessageBlockStatus.success,
        createdAt: start,
        content: content,
      );

  Future<ChatState> open() async {
    final container = ProviderContainer(
      overrides: [
        chatRepositoryProvider.overrideWithValue(repo),
        currentTopicProvider.overrideWith((ref) async => topic),
        appModelProvidersProvider.overrideWith((ref) async => const []),
      ],
    );
    addTearDown(container.dispose);
    container.listen(chatControllerProvider, (_, _) {});
    await container.read(currentTopicProvider.future);
    counter.selects.clear();
    return container.read(chatControllerProvider.future);
  }

  test('打开话题的查询次数不随消息数增长', () async {
    const count = 1200;
    await repo.saveMessages([for (var i = 0; i < count; i++) message(i)]);
    await repo.saveMessageBlocks([
      for (var i = 0; i < count; i++) block('b$i', 'm$i', 'text $i'),
    ]);
    // 首次读取会给旧数据建树并写回，这里只看之后每次打开的开销。
    await repo.getBranchMessages('t');

    final state = await open();
    expect(state.messages, hasLength(count));
    expect(state.messages.first.text, 'text 0');
    expect(state.messages.last.text, 'text ${count - 1}');
    expect(counter.on('message_rows'), 1);
    expect(counter.on('message_block_rows'), lessThan(5));
  });

  test('块的顺序以消息记录为准，没被引用的块排在最后', () async {
    await repo.saveMessages([
      message(0),
      message(1, blocks: ['second', 'first']),
    ]);
    await repo.saveMessageBlocks([
      block('b0', 'm0', 'hi'),
      block('stray', 'm1', 'C'),
      block('first', 'm1', 'B'),
      block('second', 'm1', 'A'),
    ]);
    final state = await open();
    expect(state.messages.last.blocks.map((b) => b.id), [
      'second',
      'first',
      'stray',
    ]);
    expect(state.messages.last.text, 'A\n\nB\n\nC');
  });

  test('上次运行遗留的生成中消息仍会落定，并显示落定后的内容', () async {
    await repo.saveMessages([
      message(0),
      message(1, status: MessageStatus.streaming),
      message(2),
      message(3, status: MessageStatus.streaming, blocks: const []),
    ]);
    await repo.saveMessageBlocks([
      block('b0', 'm0', 'q1'),
      block('b1', 'm1', 'partial'),
      block('b2', 'm2', 'q2'),
    ]);
    final state = await open();
    expect(state.messages.map((m) => m.status), [
      MessageStatus.success,
      MessageStatus.success,
      MessageStatus.success,
      MessageStatus.error,
    ]);
    expect(state.messages[1].text, 'partial');
    expect(state.messages[3].errorText, '回复在应用退出时被中断');
    expect((await repo.getMessage('m1'))!.status, MessageStatus.success);
  });

  test('有分叉时每条分支消息都带着兄弟分支的 id', () async {
    await repo.saveMessages([message(0), message(1)]);
    await repo.saveMessageBlocks([
      block('b0', 'm0', 'q'),
      block('b1', 'm1', 'a'),
    ]);
    await repo.getBranchMessages('t');
    await repo.saveMessage(message(2).copyWith(parentId: 'm1'));
    await repo.saveMessage(message(4).copyWith(parentId: 'm1'));
    final state = await open();
    expect(state.messages.last.branchSiblingIds, ['m2', 'm4']);
  });
}
