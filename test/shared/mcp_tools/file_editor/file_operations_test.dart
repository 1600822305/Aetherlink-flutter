import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/workspace/domain/workspace_backend.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/file_editor_read_handlers.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/file_editor_support.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/file_editor_write_handlers.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/file_io_queue.dart';

import '../../../features/workspace/in_memory_workspace_backend.dart';

class _FailingMove extends InMemoryWorkspaceBackend {
  @override
  Future<String> move(String sourcePath, String destinationParent) async {
    throw StateError('模拟远端移动失败');
  }
}

class _Candidates extends InMemoryWorkspaceBackend {
  @override
  Future<List<WorkspaceEntry>> searchFiles(
    String directory,
    String query, {
    WorkspaceSearchType searchType = WorkspaceSearchType.name,
    List<String> fileTypes = const [],
    int maxResults = 200,
    bool recursive = true,
    bool useRegex = false,
  }) async => (await listDir(directory)).take(maxResults).toList();
}

void main() {
  test('拒绝同路径覆盖和未经授权的重命名覆盖', () async {
    final backend = InMemoryWorkspaceBackend()
      ..seedFile('/src/a', 'first')
      ..seedFile('/src/b', 'other');
    final source = await backend.getFileInfo('/src/a');
    await expectLater(
      moveWorkspaceEntry(backend, source, '/src', overwrite: true),
      throwsA(isA<FileEditorError>()),
    );
    await expectLater(
      moveWorkspaceEntry(
        backend,
        source,
        '/src',
        newName: 'b',
        renameOnly: true,
      ),
      throwsA(isA<FileEditorError>()),
    );
    expect(await backend.readFile('/src/a'), 'first');
    expect(await backend.readFile('/src/b'), 'other');
  });

  test('移动失败时恢复旧目标，原文件不变', () async {
    final backend = _FailingMove()
      ..seedFile('/src/a', 'first')
      ..seedFile('/dest/a', 'other');
    final source = await backend.getFileInfo('/src/a');
    await expectLater(
      moveWorkspaceEntry(backend, source, '/dest', overwrite: true),
      throwsA(isA<FileEditorError>()),
    );
    expect(await backend.readFile('/src/a'), 'first');
    expect(await backend.readFile('/dest/a'), 'other');
    expect(await backend.listDir('/dest'), hasLength(1));
  });

  test('移动并改名只覆盖最终目标', () async {
    final backend = InMemoryWorkspaceBackend()
      ..seedFile('/src/a', 'first')
      ..seedFile('/dest/a', 'untouched')
      ..seedFile('/dest/b', 'other');
    final source = await backend.getFileInfo('/src/a');
    await moveWorkspaceEntry(
      backend,
      source,
      '/dest',
      newName: 'b',
      overwrite: true,
    );
    expect(backend.exists('/src/a'), false);
    expect(await backend.readFile('/dest/a'), 'untouched');
    expect(await backend.readFile('/dest/b'), 'first');
    expect(await backend.listDir('/dest'), hasLength(2));
  });

  test('过滤掉首批候选后继续搜索，翻页稳定且大小写能筛选文件名', () async {
    final backend = _Candidates();
    for (var i = 0; i < 300; i++) {
      backend.seedFile('/src/Item$i.txt');
    }
    backend
      ..seedFile('/src/item.dart')
      ..seedFile('/src/ItemB.dart')
      ..seedFile('/src/ItemA.dart');
    Future<Map<String, dynamic>> page(int offset) async {
      final result = await searchDirectory(backend, '/src', {
        'query': 'Item',
        'search_type': 'name',
        'glob': '*.dart',
        'case_sensitive': true,
        'max_results': 1,
        'offset': offset,
      }, reads: FileIoQueue(4));
      final json = jsonDecode(result.text) as Map<String, dynamic>;
      return json['data'] as Map<String, dynamic>;
    }

    final first = await page(0);
    expect((first['files'] as List).single['name'], 'ItemA.dart');
    expect(first['nextOffset'], 1);
    final second = await page(1);
    expect((second['files'] as List).single['name'], 'ItemB.dart');
    expect(second['hasMore'], isNot(true));
  });

  test('忽略目录不下探，目录树只保留本页路径', () async {
    final backend = InMemoryWorkspaceBackend()
      ..seedFile('/src/temp/omit.dart')
      ..seedFile('/src/lib/a.dart')
      ..seedFile('/src/lib/b.dart');
    final listing = await listRecursive(
      backend,
      '/src',
      3,
      ignoreDirs: {'temp'},
    );
    expect(backend.listDirCalls['/src/temp'], isNull);
    expect(
      renderDirectoryTree('/src', listing.entries),
      '└── lib/\n    ├── a.dart\n    └── b.dart',
    );
  });
}
