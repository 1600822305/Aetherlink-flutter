import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'package:aetherlink_flutter/core/database/app_database.dart';
import 'package:aetherlink_flutter/features/backup/data/backup_service.dart';
import 'package:aetherlink_flutter/features/backup/domain/backup_config.dart';
import 'package:aetherlink_flutter/features/backup/domain/restore_plan.dart';
import 'package:aetherlink_flutter/features/chat/data/repositories/chat_repository_impl.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_block.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_block_status.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_role.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_status.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_version.dart';
import 'package:aetherlink_flutter/shared/domain/topic.dart';

import 'backup_test_helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BackupService data safety', () {
    late AppDatabase db;
    late BackupService service;
    late Directory tempDir;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      service = BackupService(db: db);
      tempDir = await Directory.systemTemp.createTemp('aether_backup_safety');
      PathProviderPlatform.instance = FakePathProvider(tempDir.path);
    });

    tearDown(() async {
      await db.close();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'overwrite restore keeps tables the backup carries no data for',
      () async {
        await db.appSettingDao.setValue('local_only', 'keep');

        final file = await writeZipBackup(tempDir);
        await service.restoreFromFile(file);

        expect(await db.appSettingDao.getValue('local_only'), 'keep');
      },
    );

    test(
      'overwrite restore still replaces categories the backup carries',
      () async {
        await db.appSettingDao.setValue('old_key', 'old');

        final file = await writeZipBackup(
          tempDir,
          data: {
            'settings.json': [
              {'key': 'new_key', 'value': 'new'},
            ],
          },
        );
        await service.restoreFromFile(file);

        expect(await db.appSettingDao.getValue('old_key'), isNull);
        expect(await db.appSettingDao.getValue('new_key'), 'new');
      },
    );

    test('overwriting settings keeps keys excluded from export', () async {
      await db.appSettingDao.setValue('workspace_ssh_credentials', 'secret');
      await db.appSettingDao.setValue('old_key', 'old');

      final file = await writeZipBackup(
        tempDir,
        data: {
          'settings.json': [
            {'key': 'new_key', 'value': 'new'},
          ],
        },
      );
      await service.restoreFromFile(
        file,
        mode: RestoreMode.overwrite,
        selection: const RestoreSelection(
          categories: {BackupCategory.settings},
        ),
      );

      expect(
        await db.appSettingDao.getValue('workspace_ssh_credentials'),
        'secret',
      );
      expect(await db.appSettingDao.getValue('old_key'), isNull);
      expect(await db.appSettingDao.getValue('new_key'), 'new');
    });

    Topic topic({String? active}) => Topic(
      id: 't',
      name: '历史',
      assistantId: 'a',
      createdAt: DateTime.utc(2024),
      updatedAt: DateTime.utc(2024),
      activeNodeId: active,
    );
    Message message(
      String id,
      int second, {
      String? parent,
      String? ask,
      MessageRole role = MessageRole.user,
    }) => Message(
      id: id,
      topicId: 't',
      assistantId: 'a',
      role: role,
      createdAt: DateTime.utc(2024).add(Duration(seconds: second)),
      status: MessageStatus.success,
      parentId: parent,
      askId: ask,
    );

    for (final schema in [7, 12]) {
      test('ZIP schema=$schema 恢复、续聊、重进和关库重开保留消息及块', () async {
        await db.close();
        final dbFile = File('${tempDir.path}/history.sqlite');
        db = AppDatabase(NativeDatabase(dbFile));
        service = BackupService(db: db);
        final oldU = message('oldU', 1).copyWith(
          blocks: ['block'],
          versions: [
            MessageVersion(
              id: 'v1',
              messageId: 'oldU',
              blocks: ['block'],
              createdAt: DateTime.utc(2024),
            ),
          ],
          currentVersionId: 'v1',
          metadata: {
            'latestSnapshot': {
              'blocks': ['block'],
            },
          },
        );
        final oldA = message(
          'oldA',
          2,
          role: MessageRole.assistant,
          ask: 'oldU',
        );
        final oldBlock = MessageBlock.mainText(
          id: 'block',
          messageId: 'oldU',
          status: MessageBlockStatus.success,
          createdAt: oldU.createdAt,
          content: '不能丢失的历史正文',
        );
        final file = await writeZipBackup(
          tempDir,
          schemaVersion: schema,
          data: {
            'topics.json': [
              topic(active: schema == 12 ? 'newA' : null).toJson(),
            ],
            'messages.json': [
              oldU.toJson(),
              oldA.toJson(),
              if (schema == 12) ...[
                message('r', 0, role: MessageRole.root).toJson(),
                message('newU', 3, parent: 'r').toJson(),
                message(
                  'newA',
                  4,
                  parent: 'newU',
                  ask: 'newU',
                  role: MessageRole.assistant,
                ).toJson(),
              ],
            ],
            'message_blocks.json': [oldBlock.toJson()],
          },
        );
        final result = await service.restoreFromFile(file);
        expect(result.failed, 0);
        expect(result.hasWarnings, isFalse);
        expect(
          result.byCategory[BackupCategory.messages]!.succeeded,
          schema == 12 ? 5 : 2,
        );
        var repo = ChatRepositoryImpl(db);
        final expected = [
          'oldU',
          'oldA',
          if (schema == 12) ...['newU', 'newA'],
        ];
        expect((await repo.getBranchMessages('t')).map((m) => m.id), expected);
        await repo.saveMessage(message('nextU', 5));
        await repo.saveMessage(
          message('nextA', 6, ask: 'nextU', role: MessageRole.assistant),
        );
        expected.addAll(['nextU', 'nextA']);
        expect((await repo.getBranchMessages('t')).map((m) => m.id), expected);
        await db.close();
        db = AppDatabase(NativeDatabase(dbFile));
        repo = ChatRepositoryImpl(db);
        expect((await repo.getBranchMessages('t')).map((m) => m.id), expected);
        expect((await repo.getMessage('oldU'))!.blocks, ['block']);
        expect(await repo.getMessageBlock('block'), oldBlock);
        expect((await repo.getMessage('oldU'))!.createdAt, oldU.createdAt);
        expect(
          (await repo.getMessage('oldU'))!.copyWith(
            parentId: oldU.parentId,
            siblingsGroupId: oldU.siblingsGroupId,
          ),
          oldU,
        );
      });
    }

    test('merge 跳过话题仍规范化新消息，普通 ID 冲突不覆盖', () async {
      await db.topicDao.upsert(topic());
      final local = message('u', 1);
      await db.messageDao.upsert(local);
      final file = await writeZipBackup(
        tempDir,
        data: {
          'topics.json': [topic(active: 'missing').toJson()],
          'messages.json': [
            local.copyWith(blocks: ['wrong']).toJson(),
            message('a', 2, ask: 'u', role: MessageRole.assistant).toJson(),
          ],
        },
      );
      final result = await service.restoreFromFile(
        file,
        mode: RestoreMode.merge,
      );
      expect(result.skipped, 2);
      expect(result.succeeded, 1);
      expect(result.hasWarnings, isFalse);
      final repo = ChatRepositoryImpl(db);
      expect((await repo.getMessage('u'))!.blocks, isEmpty);
      expect((await repo.getBranchMessages('t')).map((m) => m.id), ['u', 'a']);
    });

    test('merge 不同根 ID 映射到本地根且保留活动分支', () async {
      await db.topicDao.upsert(topic(active: 'local'));
      final root = message('localRoot', 0, role: MessageRole.root);
      await db.messageDao.upsertAll([
        root,
        message('local', 1, parent: root.id),
      ]);
      final file = await writeZipBackup(
        tempDir,
        data: {
          'topics.json': [topic(active: 'incoming').toJson()],
          'messages.json': [
            message('incoming', 3, parent: 'remoteRoot').toJson(),
            message('remoteRoot', 0, role: MessageRole.root).toJson(),
          ],
        },
      );
      final result = await service.restoreFromFile(
        file,
        mode: RestoreMode.merge,
      );
      expect(result.skipped, 2);
      expect(result.succeeded, 1);
      expect(result.hasWarnings, isFalse);
      expect(await db.messageDao.getRootsByTopicId('t'), [root]);
      expect((await db.messageDao.getById('incoming'))!.parentId, root.id);
      expect((await db.topicDao.getById('t'))!.activeNodeId, 'local');
    });

    test('根别名不掩盖跨话题 ID 冲突', () async {
      await db.topicDao.upsert(topic(active: 'local'));
      final foreign = message(
        'remoteRoot',
        0,
        role: MessageRole.root,
      ).copyWith(topicId: 'other');
      await db.messageDao.upsertAll([
        message('localRoot', 0, role: MessageRole.root),
        message('local', 1, parent: 'localRoot'),
        foreign,
      ]);
      final file = await writeZipBackup(
        tempDir,
        data: {
          'messages.json': [
            message('remoteRoot', 0, role: MessageRole.root).toJson(),
            message('incoming', 3, parent: 'remoteRoot').toJson(),
          ],
        },
      );
      final result = await service.restoreFromFile(
        file,
        mode: RestoreMode.merge,
      );
      expect(result.unresolvedTopics, 1);
      expect(result.skipped, 1);
      expect(await db.messageDao.getById('remoteRoot'), foreign);
      expect((await db.messageDao.getById('incoming'))!.parentId, 'remoteRoot');
      expect(
        (await ChatRepositoryImpl(db).getBranchMessages('t')).map((m) => m.id),
        ['local', 'incoming'],
      );
    });

    for (final includeMessageRecords in [false, true]) {
      test('仅恢复 topics 保留本地活动选择（源含消息=$includeMessageRecords）', () async {
        final repo = ChatRepositoryImpl(db);
        await repo.saveTopic(topic());
        await repo.saveMessage(message('u', 1));
        await repo.saveMessage(
          message('a', 2, ask: 'u', role: MessageRole.assistant),
        );
        await repo.setActiveNode('t', 'u');
        final before = await db.messageDao.getAll();
        final file = await writeZipBackup(
          tempDir,
          data: {
            'topics.json': [
              topic(active: 'foreign').copyWith(name: '新标题').toJson(),
            ],
            if (includeMessageRecords)
              'messages.json': [message('foreign', 3).toJson()],
          },
        );
        await service.restoreFromFile(
          file,
          selection: const RestoreSelection(
            categories: {BackupCategory.topics},
          ),
        );
        expect((await repo.getTopic('t'))!.activeNodeId, 'u');
        expect((await repo.getTopic('t'))!.name, '新标题');
        expect(await db.messageDao.getAll(), before);
      });
    }

    test('只恢复设置不规范化无关聊天数据', () async {
      await db.topicDao.upsert(topic());
      final original = message('legacy', 1);
      await db.messageDao.upsert(original);
      final file = await writeZipBackup(
        tempDir,
        data: {
          'settings.json': [
            {'key': 'theme', 'value': 'light'},
          ],
        },
      );
      final result = await service.restoreFromFile(file);
      expect(result.succeeded, 1);
      expect(await db.messageDao.getAll(), [original]);
      expect((await db.topicDao.getById('t'))!.activeNodeId, isNull);
    });

    test('结构未解决是警告，解析错误单独计失败', () async {
      final bad = message('bad', 1, parent: 'missing');
      final file = await writeZipBackup(
        tempDir,
        data: {
          'topics.json': [topic(active: 'bad').toJson()],
          'messages.json': [
            bad.toJson(),
            {'id': 'invalid', 'role': 'user'},
          ],
        },
      );
      final result = await service.restoreFromFile(file);
      expect(result.failed, 1);
      expect(result.succeeded, 2);
      expect(result.unresolvedTopics, 1);
      expect(result.hasWarnings, isTrue);
      expect(result.summary, contains('历史结构待修复 1 个话题'));
      expect(await db.messageDao.getById('bad'), bad);
      expect((await ChatRepositoryImpl(db).getBranchMessages('t')).single, bad);
    });

    for (final phase in ['导入话题', '导入消息', '建根', '修复父节点', '活动节点']) {
      test('$phase 写入异常让整个恢复事务回滚', () async {
        final localTopic = topic().copyWith(id: 'local');
        final localMessage = message('local', 1).copyWith(topicId: 'local');
        await db.topicDao.upsert(localTopic);
        await db.messageDao.upsert(localMessage);
        final sql = switch (phase) {
          '导入话题' =>
            "CREATE TRIGGER fail_topic BEFORE INSERT ON topic_rows "
                "BEGIN SELECT RAISE(ABORT, 'injected'); END",
          '导入消息' =>
            "CREATE TRIGGER fail_import BEFORE INSERT ON message_rows "
                "WHEN NEW.id = 'oldU' BEGIN SELECT RAISE(ABORT, 'injected'); END",
          '建根' =>
            "CREATE TRIGGER fail_root BEFORE INSERT ON message_rows "
                "WHEN NEW.role = 'root' BEGIN SELECT RAISE(ABORT, 'injected'); END",
          '修复父节点' =>
            "CREATE TRIGGER fail_parent BEFORE UPDATE ON message_rows "
                "WHEN NEW.parent_id IS NOT NULL BEGIN SELECT RAISE(ABORT, 'injected'); END",
          _ =>
            "CREATE TRIGGER fail_active BEFORE UPDATE ON topic_rows "
                "BEGIN SELECT RAISE(ABORT, 'injected'); END",
        };
        await db.customStatement(sql);
        final file = await writeZipBackup(
          tempDir,
          data: {
            'topics.json': [topic().toJson()],
            'messages.json': [message('oldU', 1).toJson()],
            'settings.json': [
              {'key': 'new', 'value': 'value'},
            ],
          },
        );
        await expectLater(
          service.restoreFromFile(file),
          throwsA(predicate<Object>((e) => e.toString().contains('injected'))),
        );
        expect(await db.topicDao.getAll(), [localTopic]);
        expect(await db.messageDao.getAll(), [localMessage]);
        expect(await db.appSettingDao.getValue('new'), isNull);
      });
    }

    test('backup does not export cloud storage credentials', () async {
      await db.appSettingDao.setValue('webdav_config', '{"password":"p"}');
      await db.appSettingDao.setValue('s3_config', '{"secretAccessKey":"s"}');
      await db.appSettingDao.setValue('theme', 'dark');

      final file = await service.createBackup();
      final archive = ZipDecoder().decodeBytes(await file.readAsBytes());
      final entry = archive.findFile('settings.json')!;
      final settings =
          jsonDecode(utf8.decode(entry.content as List<int>)) as List<dynamic>;
      final keys = settings.map((e) => (e as Map)['key']).toSet();

      expect(keys, contains('theme'));
      expect(keys, isNot(contains('webdav_config')));
      expect(keys, isNot(contains('s3_config')));
    });
  });
}
