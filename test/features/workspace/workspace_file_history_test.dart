// workspace_file_history.dart 的单测：索引编解码、按文件裁剪、
// 快照记录（去重/上限/孤儿回收）与恢复读取。

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/workspace/application/workspace_file_history.dart';

void main() {
  group('index codec', () {
    test('round-trips snapshots and tolerates malformed input', () {
      final snapshots = [
        FileHistorySnapshot(
          path: '/ws/a.txt',
          savedAt: DateTime.utc(2026, 7, 16, 10),
          size: 5,
          source: '编辑器保存',
          hash: 'abc',
        ),
      ];
      final decoded = decodeFileHistoryIndex(encodeFileHistoryIndex(snapshots));
      expect(decoded, hasLength(1));
      expect(decoded.first.path, '/ws/a.txt');
      expect(decoded.first.hash, 'abc');
      expect(decoded.first.savedAt, DateTime.utc(2026, 7, 16, 10));

      expect(decodeFileHistoryIndex('not json'), isEmpty);
      expect(decodeFileHistoryIndex('{"a":1}'), isEmpty);
    });
  });

  group('pruneFileHistory', () {
    test('keeps only the newest N per path, preserving other paths', () {
      FileHistorySnapshot snap(String path, int hour) => FileHistorySnapshot(
        path: path,
        savedAt: DateTime.utc(2026, 1, 1, hour),
        size: 1,
        source: 's',
        hash: '$path-$hour',
      );
      final pruned = pruneFileHistory([
        snap('/a', 1),
        snap('/a', 2),
        snap('/a', 3),
        snap('/b', 1),
      ], maxPerFile: 2);
      expect(pruned.map((s) => s.hash), [
        '/a-2',
        '/a-3',
        '/b-1',
      ]); // /a-1 被裁掉，顺序保留
    });
  });

  group('WorkspaceFileHistoryStore', () {
    late Directory tmp;
    late WorkspaceFileHistoryStore store;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('file_history_test');
      store = WorkspaceFileHistoryStore(baseDir: tmp);
    });

    tearDown(() async {
      await tmp.delete(recursive: true);
    });

    test('records, dedups identical latest content, and reads back', () async {
      await store.record('/ws/a.txt', 'v1', source: '编辑器保存');
      await store.record('/ws/a.txt', 'v1', source: '编辑器保存'); // dedup
      await store.record('/ws/a.txt', 'v2', source: '智能体写入');

      final snapshots = await store.snapshotsFor('/ws/a.txt');
      expect(snapshots, hasLength(2));
      expect(snapshots.first.source, '智能体写入'); // newest first
      expect(await store.read(snapshots.first), 'v2');
      expect(await store.read(snapshots.last), 'v1');
    });

    test('remove drops the record and sweeps its orphan object', () async {
      await store.record('/ws/a.txt', 'v1', source: 's');
      final snapshots = await store.snapshotsFor('/ws/a.txt');
      await store.remove(snapshots.single);

      expect(await store.snapshotsFor('/ws/a.txt'), isEmpty);
      final objects = Directory('${tmp.path}/objects');
      expect(
        objects.existsSync() ? objects.listSync() : const <FileSystemEntity>[],
        isEmpty,
      );
    });

    test('skips oversized content', () async {
      final big = 'x' * (kFileHistoryMaxBytes + 1);
      await store.record('/ws/big.txt', big, source: 's');
      expect(await store.snapshotsFor('/ws/big.txt'), isEmpty);
    });

    test('连续编辑同一文件超过 30 次触发裁剪时，被检查点 pin 住的旧对象绝不被误删', () async {
      await store.record('/ws/hot.dart', 'version-0', source: '智能体写入');
      final firstSnap = (await store.snapshotsFor('/ws/hot.dart')).single;
      // 模拟活跃检查点 pin 住最初的 version-0 对象。
      await store.blobStore.pin('ckpt:task1:ledger1', [firstSnap.hash]);

      // 连续覆写 35 次（超出 kFileHistoryMaxPerFile=30，version-0 从文件历史索引中被裁掉）。
      for (var i = 1; i <= kFileHistoryMaxPerFile + 5; i++) {
        await store.record('/ws/hot.dart', 'version-$i', source: '智能体写入');
      }

      final remaining = await store.snapshotsFor('/ws/hot.dart');
      expect(remaining, hasLength(kFileHistoryMaxPerFile));
      expect(remaining.any((s) => s.hash == firstSnap.hash), isFalse);
      // 索引已裁掉，但因为被检查点 pin 住，底层对象依然完好可读！
      expect(await store.blobStore.readUtf8(firstSnap.hash), 'version-0');

      // 解除 pin 后再触发孤儿回收，对象即被清理。
      await store.blobStore.unpin('ckpt:task1:ledger1');
      await store.sweepOrphansNow();
      expect(await store.blobStore.readBytes(firstSnap.hash), isNull);
    });

    test('blobStore 支持原始 Uint8List 二进制对象与空间统计', () async {
      final raw = Uint8List.fromList([
        0x50,
        0x4B,
        0x03,
        0x04,
        0x00,
        0xFF,
        0x10,
      ]);
      final hash = await store.blobStore.putBytes(raw);
      expect(hash, isNotNull);
      expect(await store.blobStore.readBytes(hash!), raw);

      final usage = await store.blobStore.measureUsage();
      expect(usage.objectCount, 1);
      expect(usage.totalBytes, raw.length);
    });
  });
}
