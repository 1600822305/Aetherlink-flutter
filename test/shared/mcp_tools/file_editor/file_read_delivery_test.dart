import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/workspace/domain/workspace_text_ops.dart'
    as ops;
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/file_editor_read_handlers.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/file_editor_read_state.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/read/file_read_delivery.dart';

FilePage _page(String text, int start, int end) {
  final range = ops.readFileRange(text, start, end);
  return FilePage.fromRange(
    path: '/lib/a.dart',
    key: 'file',
    range: range,
    version: FileReadRecord(
      mtime: 0,
      size: text.length,
      contentHash: range.contentHash,
    ),
  );
}

void main() {
  test('范围切片保留换行符，空行、末尾换行与越界不增加虚假行', () {
    const text = 'a\r\n\n末行\n';
    final range = ops.readFileRange(text, 2, 30);
    expect(range.content, '\n末行\n');
    expect(range.contentHash, ops.fileHash(text));
    expect(range.rangeHash, ops.rangeHash(text, 2, 30));
    expect(range.totalLines, 3);
    expect(ops.readFileRange(text, 4, 20).content, isEmpty);
    expect(ops.readFileRange('', 1, 1).totalLines, 0);
  });

  test('同版本分页乱序合并，移除任意一页不再允许覆盖', () {
    final store = FileReadStateStore();
    final delivery = FileReadDelivery(store, 'run');
    const source = 'one\r\ntwo\nthree';
    final first = _page(source, 1, 1).render(100);
    final rest = _page(source, 2, 3).render(100);
    expect(first.data['nextLine'], 2);
    expect(first.data['content'], '1 | one\r\n');
    delivery.stage('first', [first.receipt!]);
    delivery.stage('rest', [rest.receipt!]);
    expect(store.lookup('run', 'file'), isNull);
    delivery.synchronize(['rest', 'first']);
    expect(store.lookup('run', 'file')!.isPartialView, isFalse);
    delivery.synchronize(['rest', '[已清除]']);
    expect(store.lookup('run', 'file')!.isPartialView, isTrue);
    delivery.synchronize([]);
    expect(store.lookup('run', 'file'), isNull);
  });

  test('整行预算只能登记实际返回的范围，长行永远留有缺口', () {
    final result = _page('a\nb\nc', 1, 3).render(6);
    expect(result.data['endLine'], 1);
    expect(result.data['nextLine'], 2);
    expect(result.receipt!.record.isPartialView, isTrue);
    final long = _page('a\n${'x' * 2001}\nc', 1, 3).render(5000);
    expect(long.receipt!.record.coverage, [
      (start: 1, end: 1),
      (start: 3, end: 3),
    ]);
    expect(long.data['complete'], false);
    expect(_page('', 1, 500).render(10).data['complete'], true);
  });

  test('mtime 与长度相同也不能合并其他版本或其他后端的记录', () {
    final first = _page('a\nb', 1, 1).render(30).receipt!.record;
    final second = _page('c\nb', 2, 2).render(30).receipt!.record;
    expect(second.merge(first).isPartialView, isTrue);
    expect(
      isStaleForEdit(first, mtime: 0, currentContentHash: second.contentHash),
      isTrue,
    );
    final store = FileReadStateStore();
    expect(store.keyFor(Object(), '/a'), isNot(store.keyFor(Object(), '/a')));
  });

  test('被截断、被改写和过期的读取不能恢复旧的全文权限', () {
    final store = FileReadStateStore();
    final delivery = FileReadDelivery(store, 'run');
    final receipt = _page('a\nb', 1, 2).render(30).receipt!;
    delivery.stage('original', [receipt]);
    delivery.synchronize(['orig…']);
    expect(store.lookup('run', 'file'), isNull);
    delivery.stage('original', [receipt]);
    delivery.synchronize(['original', 'original']);
    store.invalidate('file');
    delivery.synchronize(['original']);
    expect(store.lookup('run', 'file'), isNull);
  });

  test('小文件让出额度，20 个大文件也各自有份', () {
    expect(allocateReadBudgets([1000, 20000, 20000, 20000, 20000]), [
      1000,
      14750,
      14750,
      14750,
      14750,
    ]);
    expect(allocateReadBudgets(List.filled(20, 20000)), everyElement(3000));
  });

  test('共享读取队列最多四路，失败也会释放名额，返回顺序不变', () async {
    final queue = FileReadStateStore().reads;
    final gate = Completer<void>();
    var started = 0;
    final pending = List.generate(
      12,
      (i) => queue
          .run(() async {
            started++;
            await gate.future;
            if (i == 2) throw StateError('模拟失败');
            return i;
          })
          .catchError((Object _) => -1),
    );
    await Future<void>.delayed(Duration.zero);
    expect(started, 4);
    gate.complete();
    expect(await Future.wait(pending), [0, 1, -1, 3, 4, 5, 6, 7, 8, 9, 10, 11]);
  });
  test('同一后端的写入共用队列，另一台远端不阻塞', () async {
    final store = FileReadStateStore();
    final host = Object();
    final gate = Completer<void>();
    final log = <int>[];
    final first = store.mutationsFor(host).run(() async {
      log.add(1);
      await gate.future;
    });
    final second = store.mutationsFor(host).run(() async => log.add(2));
    await store.mutationsFor(Object()).run(() async => log.add(3));
    expect(log, [1, 3]);
    gate.complete();
    await Future.wait([first, second]);
    expect(log, [1, 3, 2]);
  });
}
