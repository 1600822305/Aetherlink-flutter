import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/core/database/app_database.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_role.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_status.dart';
import 'package:aetherlink_flutter/features/chat/domain/message_tree_integrity.dart';
import 'package:aetherlink_flutter/shared/domain/topic.dart';

void main() {
  late AppDatabase db;
  final now = DateTime.utc(2024);
  final topic = Topic(
    id: 't',
    name: 't',
    assistantId: 'a',
    createdAt: now,
    updatedAt: now,
  );
  final legacy = Message(
    id: 'u',
    topicId: 't',
    assistantId: 'a',
    role: MessageRole.user,
    status: MessageStatus.success,
    createdAt: now,
  );

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await db.topicDao.upsert(topic);
    await db.messageDao.upsert(legacy);
  });
  tearDown(() => db.close());

  test('规范化第二次零写入，返回最新快照且真实列和 JSON 一致', () async {
    final first = await db.messageDao.ensureTopicMessageTree('t');
    expect(first.status, MessageTreeIntegrityStatus.repaired);
    expect(first.topic!.activeNodeId, 'u');
    for (final table in ['message_rows', 'topic_rows']) {
      for (final operation in ['INSERT', 'UPDATE', 'DELETE']) {
        await db.customStatement(
          'CREATE TRIGGER fail_${table}_$operation '
          'BEFORE $operation ON $table BEGIN '
          "SELECT RAISE(ABORT, '不应重复写入'); END",
        );
      }
    }
    final second = await db.messageDao.ensureTopicMessageTree('t');
    expect(second.status, MessageTreeIntegrityStatus.valid);
    expect(second.messages, first.messages);
    expect(second.topic, first.topic);
    for (final row in await db.select(db.messageRows).get()) {
      expect(row.parentId, row.data.parentId);
      expect(row.siblingsGroupId, row.data.siblingsGroupId);
      expect(row.role, row.data.role.name);
    }
  });

  test('懒修复失败回滚根和已改消息，下次可重试', () async {
    await db.customStatement(
      'CREATE TRIGGER fail_topic BEFORE UPDATE ON topic_rows '
      "BEGIN SELECT RAISE(ABORT, 'injected'); END",
    );
    await expectLater(
      db.messageDao.ensureTopicMessageTree('t'),
      throwsA(anything),
    );
    expect(await db.messageDao.getAll(), [legacy]);
    expect(await db.topicDao.getById('t'), topic);
    await db.customStatement('DROP TRIGGER fail_topic');
    expect(
      (await db.messageDao.ensureTopicMessageTree('t')).status,
      MessageTreeIntegrityStatus.repaired,
    );
  });

  test('规范化后再次导入扁平数据不受缓存影响', () async {
    await db.messageDao.ensureTopicMessageTree('t');
    await db.messageDao.upsert(legacy);
    expect(
      (await db.messageDao.ensureTopicMessageTree('t')).status,
      MessageTreeIntegrityStatus.repaired,
    );
    expect((await db.messageDao.getById('u'))!.parentId, isNotNull);
  });

  test('跨话题父引用不改写且保留异常快照', () async {
    await db.messageDao.upsert(
      legacy.copyWith(id: 'foreign', topicId: 'other'),
    );
    final damaged = legacy.copyWith(parentId: 'foreign');
    await db.messageDao.upsert(damaged);
    final result = await db.messageDao.ensureTopicMessageTree('t');
    expect(result.status, MessageTreeIntegrityStatus.unresolved);
    expect(result.messages, [damaged]);
    expect(await db.messageDao.getById('u'), damaged);
    expect(await db.messageDao.getRootsByTopicId('t'), isEmpty);
  });
}
