import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/core/database/app_database.dart';
import 'package:aetherlink_flutter/features/chat/data/repositories/chat_repository_impl.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_role.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_status.dart';
import 'package:aetherlink_flutter/shared/domain/topic.dart';

/// PR-3: tree maintenance on writes (ChatRepositoryImpl.saveMessage) and the
/// tree-ordered read (getBranchMessages).
void main() {
  late AppDatabase db;
  late ChatRepositoryImpl repo;
  var clock = DateTime.utc(2024, 3, 1);

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = ChatRepositoryImpl(db);
    clock = DateTime.utc(2024, 3, 1);
  });

  tearDown(() async {
    await db.close();
  });

  DateTime tick() => clock = clock.add(const Duration(seconds: 1));

  Message userMsg(String id, String topicId) => Message(
    id: id,
    role: MessageRole.user,
    assistantId: 'asst-1',
    topicId: topicId,
    createdAt: tick(),
    status: MessageStatus.success,
  );

  Message assistantMsg(String id, String topicId, String askId) => Message(
    id: id,
    role: MessageRole.assistant,
    assistantId: 'asst-1',
    topicId: topicId,
    createdAt: tick(),
    status: MessageStatus.success,
    askId: askId,
  );

  Future<void> seedTopic(String id) => repo.saveTopic(
    Topic(
      id: id,
      assistantId: 'asst-1',
      name: id,
      createdAt: DateTime.utc(2024, 1, 1),
      updatedAt: DateTime.utc(2024, 1, 1),
    ),
  );

  test('first send on a new topic lazily creates the virtual root', () async {
    await seedTopic('t1');
    await repo.saveMessage(userMsg('u1', 't1'));

    final root = await db.messageDao.getRootByTopicId('t1');
    expect(root, isNotNull);
    expect(root!.role, MessageRole.root);

    final u1 = await repo.getMessage('u1');
    expect(u1!.parentId, root.id); // first turn hangs off the root
    final t1 = await repo.getTopic('t1');
    expect(t1!.activeNodeId, 'u1'); // active leaf advanced to the user message
  });

  test(
    'a user→assistant turn chains the tree and advances activeNodeId',
    () async {
      await seedTopic('t2');
      await repo.saveMessage(userMsg('u1', 't2'));
      await repo.saveMessage(assistantMsg('a1', 't2', 'u1'));

      final a1 = await repo.getMessage('a1');
      expect(
        a1!.parentId,
        'u1',
      ); // assistant hangs off the user message (askId)
      final t2 = await repo.getTopic('t2');
      expect(t2!.activeNodeId, 'a1'); // leaf is now the assistant reply

      // Second turn chains off the previous assistant.
      await repo.saveMessage(userMsg('u2', 't2'));
      final u2 = await repo.getMessage('u2');
      expect(u2!.parentId, 'a1');
      await repo.saveMessage(assistantMsg('a2', 't2', 'u2'));
      final t2b = await repo.getTopic('t2');
      expect(t2b!.activeNodeId, 'a2');

      // getBranchMessages returns the linear conversation (root excluded).
      final shown = await repo.getBranchMessages('t2');
      expect(shown.map((m) => m.id), ['u1', 'a1', 'u2', 'a2']);
    },
  );

  test('only one virtual root is ever created for a topic', () async {
    await seedTopic('t3');
    await repo.saveMessage(userMsg('u1', 't3'));
    await repo.saveMessage(assistantMsg('a1', 't3', 'u1'));
    await repo.saveMessage(userMsg('u2', 't3'));

    final roots = (await db.messageDao.getAll())
        .where((m) => m.topicId == 't3' && m.role == MessageRole.root)
        .toList();
    expect(roots, hasLength(1));
  });

  test('updates (copyWith) keep their parentId — no re-attach', () async {
    await seedTopic('t4');
    await repo.saveMessage(userMsg('u1', 't4'));
    await repo.saveMessage(assistantMsg('a1', 't4', 'u1'));

    final a1 = await repo.getMessage('a1');
    // Simulate a streaming status update like the controller does.
    await repo.saveMessage(a1!.copyWith(status: MessageStatus.success));
    final reloaded = await repo.getMessage('a1');
    expect(reloaded!.parentId, 'u1'); // unchanged
    final t4 = await repo.getTopic('t4');
    expect(t4!.activeNodeId, 'a1'); // not knocked backwards
  });

  test('未先打开的旧话题发送完整一轮仍保留历史', () async {
    await seedTopic('old');
    await db.messageDao.upsertAll([
      userMsg('u1', 'old'),
      assistantMsg('a1', 'old', 'u1'),
    ]);
    await repo.saveMessage(userMsg('u2', 'old'));
    await repo.saveMessage(assistantMsg('a2', 'old', 'u2'));
    expect((await repo.getBranchMessages('old')).map((m) => m.id), [
      'u1',
      'a1',
      'u2',
      'a2',
    ]);
    for (final row in await db.select(db.messageRows).get()) {
      expect(row.parentId, row.data.parentId);
      expect(row.siblingsGroupId, row.data.siblingsGroupId);
    }
  });

  test('旧状态更新先建树，随后旧 null-parent 终态快照不会回退活动节点', () async {
    await seedTopic('old');
    final u = userMsg('u1', 'old');
    final a = assistantMsg('a1', 'old', 'u1');
    final b = assistantMsg('b1', 'old', 'u1');
    await db.messageDao.upsertAll([u, a, b]);
    await repo.saveMessage(u.copyWith(status: MessageStatus.success));
    final repaired = await repo.getMessage('a1');
    expect(repaired!.parentId, 'u1');
    expect(repaired.siblingsGroupId, greaterThan(0));
    await repo.saveMessage(userMsg('u2', 'old'));
    await repo.saveMessage(a.copyWith(status: MessageStatus.success));
    expect(
      (await repo.getMessage('a1'))!.siblingsGroupId,
      repaired.siblingsGroupId,
    );
    expect((await repo.getMessage('a1'))!.parentId, 'u1');
    expect((await repo.getTopic('old'))!.activeNodeId, 'u2');
  });

  test('混合树打开自动拼接，旧非空 parent 快照也不能撤销修复', () async {
    await seedTopic('mixed');
    final oldU = userMsg('oldU', 'mixed');
    final oldA = assistantMsg('oldA', 'mixed', 'oldU');
    final root = userMsg('root', 'mixed').copyWith(role: MessageRole.root);
    final newU = userMsg('newU', 'mixed').copyWith(parentId: root.id);
    final newA = assistantMsg(
      'newA',
      'mixed',
      newU.id,
    ).copyWith(parentId: newU.id);
    await db.messageDao.upsertAll([oldU, oldA, root, newU, newA]);
    await repo.setActiveNode('mixed', newA.id);
    expect((await repo.getBranchMessages('mixed')).map((m) => m.id), [
      'oldU',
      'oldA',
      'newU',
      'newA',
    ]);
    await repo.saveMessage(newU.copyWith(status: MessageStatus.success));
    expect((await repo.getMessage('newU'))!.parentId, 'oldA');
    expect((await repo.getTopic('mixed'))!.activeNodeId, 'newA');
    final before = await db.messageDao.getAll();
    await repo.getBranchMessages('mixed');
    expect(await db.messageDao.getAll(), before);
  });

  test('正常分叉不会因投影数量较少被当作损坏', () async {
    await seedTopic('fork');
    await repo.saveMessage(userMsg('u', 'fork'));
    await repo.saveMessage(assistantMsg('a', 'fork', 'u'));
    await repo.setActiveNode('fork', 'u');
    expect((await repo.getBranchMessages('fork')).map((m) => m.id), ['u']);
    await repo.saveMessage(assistantMsg('b', 'fork', 'u'));
    expect((await repo.getBranchMessages('fork')).map((m) => m.id), ['u', 'b']);
    await repo.setActiveNode('fork', 'a');
    expect((await repo.getBranchMessages('fork')).map((m) => m.id), ['u', 'a']);
  });

  test('不能判断的混合树不漏历史、不改旧行、不推进活动链', () async {
    await seedTopic('bad');
    final root = userMsg('r', 'bad').copyWith(role: MessageRole.root);
    final linked = userMsg('linked', 'bad').copyWith(parentId: 'r');
    final orphan = userMsg('orphan', 'bad');
    await db.messageDao.upsertAll([root, linked, orphan]);
    await repo.setActiveNode('bad', linked.id);
    expect((await repo.getBranchMessages('bad')).map((m) => m.id), [
      'linked',
      'orphan',
    ]);
    await repo.saveMessage(userMsg('next', 'bad'));
    expect((await repo.getMessage('next'))!.parentId, isNull);
    expect((await repo.getMessage('orphan')), orphan);
    expect((await repo.getMessage('linked')), linked);
    expect((await repo.getTopic('bad'))!.activeNodeId, 'linked');
    expect((await repo.getBranchMessages('bad')).map((m) => m.id), [
      'linked',
      'orphan',
      'next',
    ]);
  });

  test('显式 parent 只能接入当前话题的合法树', () async {
    await seedTopic('one');
    await seedTopic('two');
    await repo.saveMessage(userMsg('u1', 'one'));
    await repo.saveMessage(userMsg('u2', 'two'));
    await repo.saveMessage(userMsg('a', 'one').copyWith(parentId: 'u1'));
    expect((await repo.getMessage('a'))!.parentId, 'u1');
    await repo.saveMessage(userMsg('bad', 'one').copyWith(parentId: 'u2'));
    expect((await repo.getMessage('bad'))!.parentId, isNull);
    expect((await repo.getTopic('one'))!.activeNodeId, 'a');
    expect((await repo.getBranchMessages('one')).map((m) => m.id), [
      'u1',
      'a',
      'bad',
    ]);
  });

  test('健康消息流式更新只主键查询和写入，不扫描话题', () async {
    await db.close();
    final statements = <String>[];
    await runZoned(
      () async {
        db = AppDatabase(NativeDatabase.memory(logStatements: true));
        repo = ChatRepositoryImpl(db);
        await seedTopic('stream');
        final initial = userMsg('u', 'stream');
        await repo.saveMessage(initial);
        statements.clear();
        await repo.saveMessage(initial.copyWith(status: MessageStatus.success));
      },
      zoneSpecification: ZoneSpecification(
        print: (self, parent, zone, line) => statements.add(line),
      ),
    );
    final selects = statements.where((s) => s.contains('SELECT')).toList();
    expect(selects, hasLength(1));
    expect(selects.single, contains('WHERE'));
    expect(selects.single, isNot(contains('topic_id =')));
  });

  test('getBranchMessages on an empty topic returns empty', () async {
    await seedTopic('t5');
    expect(await repo.getBranchMessages('t5'), isEmpty);
  });
}
