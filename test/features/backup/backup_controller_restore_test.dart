import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:aetherlink_flutter/core/database/app_database.dart';
import 'package:aetherlink_flutter/core/database/database_provider.dart';
import 'package:aetherlink_flutter/features/backup/application/backup_controller.dart';
import 'package:aetherlink_flutter/features/backup/domain/backup_config.dart';
import 'package:aetherlink_flutter/features/backup/domain/backup_file_item.dart';
import 'package:aetherlink_flutter/features/backup/domain/restore_plan.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_role.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_status.dart';
import 'package:aetherlink_flutter/shared/domain/topic.dart';

import 'backup_test_helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final entry in ['local', 'selective', 'webdav', 's3']) {
    test('$entry 恢复入口在零失败时仍显示结构警告', () async {
      SharedPreferences.setMockInitialValues({});
      final dir = await Directory.systemTemp.createTemp('restore_warning');
      PathProviderPlatform.instance = FakePathProvider(dir.path);
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      try {
        const config = S3Config(
          endpoint: 'https://backup.invalid',
          bucket: 'test',
          accessKeyId: 'test-key',
          secretAccessKey: 'test-secret',
        );
        await db.appSettingDao.setValue('s3_config', config.toJsonString());
        final loaded = Completer<void>();
        final subscription = container.listen(backupControllerProvider, (
          _,
          state,
        ) {
          if (state.s3Config.endpoint == config.endpoint &&
              !loaded.isCompleted) {
            loaded.complete();
          }
        });
        await loaded.future.timeout(const Duration(seconds: 5));
        subscription.close();
        final now = DateTime.utc(2024);
        final file = await writeZipBackup(
          dir,
          data: {
            'topics.json': [
              Topic(
                id: 't',
                assistantId: 'a',
                name: 't',
                createdAt: now,
                updatedAt: now,
              ).toJson(),
            ],
            'messages.json': [
              Message(
                id: 'bad',
                topicId: 't',
                assistantId: 'a',
                role: MessageRole.user,
                status: MessageStatus.success,
                createdAt: now,
                parentId: 'missing',
              ).toJson(),
            ],
          },
        );
        final bytes = await file.readAsBytes();
        final controller = container.read(backupControllerProvider.notifier);
        final item = BackupFileItem(
          href: Uri.parse('https://backup.invalid/remote.zip'),
          displayName: 'remote.zip',
        );
        await http.runWithClient(
          () async {
            switch (entry) {
              case 'local':
                await controller.restoreFromLocal(
                  file.path,
                  RestoreMode.overwrite,
                );
              case 'selective':
                final result = await controller.restoreSelective(
                  file.path,
                  const RestoreSelection(
                    categories: {
                      BackupCategory.topics,
                      BackupCategory.messages,
                    },
                  ),
                );
                expect(result!.failed, 0);
                expect(result.unresolvedTopics, 1);
              case 'webdav':
                await controller.restoreFromWebDav(item, RestoreMode.overwrite);
              case 's3':
                await controller.restoreFromS3(item, RestoreMode.overwrite);
            }
          },
          () => MockClient((request) async {
            expect(request.method, 'GET');
            expect(request.url.host, 'backup.invalid');
            return http.Response.bytes(bytes, 200);
          }),
        );
        final state = container.read(backupControllerProvider);
        expect(state.status, BackupStatus.success, reason: state.message);
        expect(state.message, contains('历史结构待修复 1 个话题'));
        expect(state.message, isNot(contains('失败')));
      } finally {
        container.dispose();
        await db.close();
        await dir.delete(recursive: true);
      }
    });
  }
}
