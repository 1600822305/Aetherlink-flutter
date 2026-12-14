import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/agent/data/checkpoint_storage_store.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_models.dart';

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('ckpt_store_');
  });
  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  group('CheckpointRepoRegistry', () {
    CheckpointRepoRegistry open() => CheckpointRepoRegistry(
      resolveFile: () async => File('${dir.path}/registry.json'),
    );

    test('未完整发现过的工作区：快照追加被忽略，仍需发现', () async {
      final r = open();
      await r.addIfTracked('ws', ['/repo']);
      expect(await r.rootsFor('ws'), isNull);
    });

    test('发现后记录可信（含空集），之后的快照追加生效并持久化', () async {
      final r = open();
      await r.recordDiscovered('empty', const []);
      expect(await r.rootsFor('empty'), isEmpty);

      await r.recordDiscovered('ws', ['/a']);
      await r.addIfTracked('ws', ['/b', '']);
      expect(await r.rootsFor('ws'), {'/a', '/b'});

      final reopened = open();
      expect(await reopened.rootsFor('ws'), {'/a', '/b'});
      expect(await reopened.rootsFor('empty'), isEmpty);
    });

    test('文件损坏时视为未知，不抛异常', () async {
      File('${dir.path}/registry.json').writeAsStringSync('{oops');
      expect(await open().rootsFor('ws'), isNull);
    });
  });

  group('CheckpointStorageCacheStore', () {
    test('快照读写往返', () async {
      final store = CheckpointStorageCacheStore(
        resolveFile: () async => File('${dir.path}/cache.json'),
      );
      expect(await store.read(), isNull);
      final at = DateTime(2026, 12, 15, 3, 30);
      await store.write(
        CheckpointStorageSnapshot(
          measuredAt: at,
          summaries: const [
            CheckpointStorageSummary(
              workspaceId: 'ws',
              workspaceName: '项目',
              canExec: true,
              gitRepoCount: 1,
              gitRefCount: 5,
              gitIndexBytes: 2048,
              ledgerCount: 2,
              ledgerObjectCount: 7,
              ledgerBytes: 512,
            ),
          ],
        ),
      );
      final snap = await store.read();
      expect(snap!.measuredAt, at);
      final s = snap.summaries.single;
      expect(s.workspaceName, '项目');
      expect(s.gitRefCount, 5);
      expect(s.totalBytes, 2560);
      expect(s.ledgerObjectCount, 7);
    });
  });
}
