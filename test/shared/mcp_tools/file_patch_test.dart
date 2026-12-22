import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/workspace/domain/workspace_text_ops.dart'
    show fileHash;
import 'package:aetherlink_flutter/shared/domain/file_patch.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/file_editor_read_state.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/file_editor_support.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/file_editor_write_handlers.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/patch/patch_hunks.dart';

import '../../features/workspace/in_memory_workspace_backend.dart';

class _Backend extends InMemoryWorkspaceBackend {
  void Function(String path)? afterWrite;

  @override
  Future<void> writeFile(
    String path,
    String content, {
    bool append = false,
  }) async {
    seedFile(path, content);
    afterWrite?.call(path);
  }

  @override
  Future<bool> isSymbolicLink(String path) async => path == '/link';
}

FilePatch _patch(String body, {bool dryRun = false}) => FilePatch.parse({
  'patch': '*** Begin Patch\n$body\n*** End Patch',
  'dry_run': dryRun,
});

void main() {
  late _Backend backend;
  late FileReadStateStore store;
  late PatchTransaction transaction;
  var canceled = false;
  final history = <String>[];

  void seed(String path, String text, {bool partial = false}) {
    backend.seedFile(path, text);
    final total = countLines(text);
    store.record(
      'task',
      store.keyFor(backend, path),
      FileReadRecord(
        mtime: 0,
        size: text.length,
        contentHash: fileHash(text),
        totalLines: total,
        coverage: partial ? [] : [(start: 1, end: total)],
      ),
    );
  }

  setUp(() {
    canceled = false;
    history.clear();
    backend = _Backend();
    store = FileReadStateStore();
    transaction = PatchTransaction(
      backend,
      '/',
      store,
      'task',
      isCanceled: () => canceled,
      saveHistory: (path, _) async {
        history.add(path);
      },
    );
  });

  test('拒绝越界、源目标别名和文件目录重叠', () {
    for (final path in ['../a', '/a', '.git/config', r'a\b', 'a//b', 'a/./b']) {
      expect(() => _patch('*** Add File: $path\n+x'), throwsFormatException);
    }
    expect(
      () => _patch('*** Update File: a\n*** Move to: A'),
      throwsFormatException,
    );
    expect(
      () => _patch('*** Add File: a\n*** Add File: a/b'),
      throwsFormatException,
    );
  });

  test('多块按原坐标匹配，保留 CRLF 及文件末尾换行状态', () {
    final file = _patch(
      '*** Update File: a\n@@\n-a\n+A\n@@ -3 +3 @@\n-c\n+C',
    ).files.single;
    expect(applyPatchHunks(file, 'a\r\nb\r\nc'), 'A\r\nb\r\nC');
    expect(() => applyPatchHunks(file, 'a\na\nc'), throwsFormatException);
    final bad = _patch(
      '*** Update File: a\n@@ -1 +1,2 @@\n-a\n+A',
    ).files.single;
    expect(() => applyPatchHunks(bad, 'a'), throwsFormatException);
  });

  test('预演不写历史，实际执行可组合新增、移动修改及删除', () async {
    seed('/a', 'a\n');
    seed('/b', 'b\n');
    const body =
        '*** Add File: dir/c\n+c\n*** Update File: a\n*** Move to: dir/d\n@@\n-a\n+A\n*** Delete File: b';
    final preview = await transaction.run(_patch(body, dryRun: true));
    expect(preview['linesAdded'], 2);
    expect(preview['linesRemoved'], 2);
    expect(history, isEmpty);
    expect(backend.exists('/dir'), isFalse);
    await transaction.run(_patch(body));
    expect(history, ['/a', '/b']);
    expect(await backend.readFile('/dir/d'), 'A\n');
    expect(await backend.readFile('/dir/c'), 'c\n');
    expect(backend.exists('/a'), isFalse);
    expect(backend.exists('/b'), isFalse);
  });

  test('最后一项版本过期、未完整读取或经过链接时整批不写', () async {
    seed('/a', 'old');
    backend.seedFile('/a', 'new');
    seed('/b', 'one\ntwo', partial: true);
    backend.seedDir('/link');
    for (final last in [
      '*** Delete File: a',
      '*** Delete File: b',
      '*** Add File: link/a\n+x',
    ]) {
      await expectLater(
        transaction.run(_patch('*** Add File: first\n+x\n$last')),
        throwsA(isA<FileEditorError>()),
      );
      expect(backend.exists('/first'), isFalse);
      expect(history, isEmpty);
    }
  });

  test('最后一次写入时取消，逆序恢复删除、移动及新建目录', () async {
    seed('/a', 'a');
    seed('/b', 'b');
    backend.afterWrite = (_) => canceled = true;
    await expectLater(
      transaction.run(
        _patch(
          '*** Delete File: a\n*** Add File: dir/c\n+c\n*** Update File: b\n*** Move to: dir/d\n@@\n-b\n+B',
        ),
      ),
      throwsA(isA<FileEditorError>()),
    );
    expect(await backend.readFile('/a'), 'a');
    expect(await backend.readFile('/b'), 'b');
    expect(backend.exists('/dir'), isFalse);
  });

  test('写入后报错且另一文件被外部更新，保留新版本并报告路径', () async {
    seed('/a', 'a');
    seed('/b', 'b');
    backend.afterWrite = (path) {
      if (path != '/b') return;
      backend.afterWrite = null;
      backend.seedFile('/a', 'external');
      throw StateError('connection lost');
    };
    await expectLater(
      transaction.run(
        _patch(
          '*** Update File: a\n@@\n-a\n+A\n*** Update File: b\n@@\n-b\n+B',
        ),
      ),
      throwsA(
        isA<FileEditorError>().having(
          (e) => e.message,
          'message',
          contains('未能恢复：a'),
        ),
      ),
    );
    expect(await backend.readFile('/a'), 'external');
    expect(await backend.readFile('/b'), 'b');
  });
}
