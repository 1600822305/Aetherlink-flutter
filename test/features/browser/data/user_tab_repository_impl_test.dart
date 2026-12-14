import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/browser/data/repositories/user_tab_repository_impl.dart';
import 'package:aetherlink_flutter/features/browser/domain/entities/user_tab_snapshot.dart';

void main() {
  late Directory root;
  late UserTabRepositoryImpl repository;

  setUp(() {
    root = Directory.systemTemp.createTempSync('user_tabs_test');
    repository = UserTabRepositoryImpl(rootDir: () async => root);
  });

  tearDown(() => root.deleteSync(recursive: true));

  File file() => File('${root.path}/browser/user_tabs.json');

  test('missing file loads as empty', () async {
    final snapshot = await repository.load();
    expect(snapshot.tabs, isEmpty);
    expect(snapshot.selectedId, isNull);
  });

  test('round-trips tabs and selection', () async {
    await repository.save(
      const UserTabSnapshot(
        tabs: [SavedUserTab(id: 'user::web1', url: 'https://a.dev/')],
        selectedId: 'user::web1',
      ),
    );
    final snapshot = await repository.load();
    expect(snapshot.tabs.single.id, 'user::web1');
    expect(snapshot.tabs.single.url, 'https://a.dev/');
    expect(snapshot.selectedId, 'user::web1');
  });

  test('reads files written before the refactor', () async {
    file()
      ..createSync(recursive: true)
      ..writeAsStringSync(
        '{"version":1,"selected":"user::web2","tabs":'
        '[{"id":"user::web2","url":"https://b.dev/"},{"id":3}]}',
      );
    final snapshot = await repository.load();
    expect(snapshot.tabs.map((t) => t.id), ['user::web2']);
    expect(snapshot.selectedId, 'user::web2');
  });

  test('corrupt or unknown versions load as empty', () async {
    file()
      ..createSync(recursive: true)
      ..writeAsStringSync('{not json');
    expect((await repository.load()).tabs, isEmpty);
    file().writeAsStringSync('{"version":2,"tabs":[]}');
    expect((await repository.load()).tabs, isEmpty);
  });
}
