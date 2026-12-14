import 'package:aetherlink_browser/aetherlink_browser.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_tabs_controller.dart';
import 'package:aetherlink_flutter/features/browser/domain/entities/user_tab_snapshot.dart';
import 'package:aetherlink_flutter/features/browser/domain/repositories/user_tab_repository.dart';

class _FakeRepository implements UserTabRepository {
  _FakeRepository([this.snapshot = UserTabSnapshot.empty]);

  final UserTabSnapshot snapshot;
  final List<UserTabSnapshot> saved = [];

  @override
  Future<UserTabSnapshot> load() async => snapshot;

  @override
  Future<void> save(UserTabSnapshot snapshot) async => saved.add(snapshot);
}

/// 这些用例只走标签簿记，从不打开页面；真建 WebView 就是 bug。
BrowserSessionManager _manager() => BrowserSessionManager(
  factory: () => throw StateError('tests must not open a WebView'),
);

const _two = UserTabSnapshot(
  tabs: [
    SavedUserTab(id: 'user::web3', url: 'https://a.dev/'),
    SavedUserTab(id: 'user::web7', url: 'https://b.dev/'),
  ],
  selectedId: 'user::web3',
);

void main() {
  late BrowserSessionManager manager;
  late _FakeRepository repository;
  late BrowserTabsController tabs;

  void build([UserTabSnapshot snapshot = UserTabSnapshot.empty]) {
    manager = _manager();
    repository = _FakeRepository(snapshot);
    tabs = BrowserTabsController(manager: manager, repository: repository);
  }

  tearDown(() => tabs.dispose());

  test('nothing is shown before restore completes', () {
    build();
    expect(tabs.resolve(showTabs: false), isNull);
  });

  test('an empty restore opens a draft tab on the start page', () async {
    build();
    await tabs.restore();
    final view = tabs.resolve(showTabs: false)!;
    expect(view.id, startsWith('user::web'));
    expect(view.info, isNull);
    expect(tabs.draftId, view.id);
    expect(view.tabs, hasLength(1));
  });

  test(
    'restore brings back saved tabs and continues the id sequence',
    () async {
      build(_two);
      expect(await tabs.restore(), isFalse);
      final view = tabs.resolve(showTabs: false)!;
      expect(view.id, 'user::web3');
      expect(view.tabs.map((t) => t.id), ['user::web3', 'user::web7']);
      expect(view.needsReopen, isTrue);
      expect(tabs.urlOf('user::web7'), 'https://b.dev/');
      expect(tabs.newUserTabId(), 'user::web8');
    },
  );

  test('the tab switcher does not trigger lazy reopening', () async {
    build(_two);
    await tabs.restore();
    expect(tabs.resolve(showTabs: true)!.needsReopen, isFalse);
  });

  test('only the first resolve of a tab is fresh', () async {
    build(_two);
    await tabs.restore();
    expect(tabs.resolve(showTabs: false)!.isFresh, isTrue);
    expect(tabs.resolve(showTabs: false)!.isFresh, isFalse);
    tabs.select('user::web7');
    expect(tabs.resolve(showTabs: false)!.isFresh, isTrue);
  });

  test('saveNow persists user tabs with the selection', () async {
    build(_two);
    await tabs.restore();
    tabs.select('user::web7');
    tabs.saveNow();
    final saved = repository.saved.last;
    expect(saved.tabs.map((t) => t.id), ['user::web3', 'user::web7']);
    expect(saved.selectedId, 'user::web7');
  });

  test('home and drafts', () async {
    build(_two);
    await tabs.restore();
    tabs.resolve(showTabs: false);
    tabs.goHome('user::web3');
    expect(tabs.resolve(showTabs: false)!.isHome, isTrue);
    tabs.leaveHome();
    expect(tabs.resolve(showTabs: false)!.isHome, isFalse);

    final forgotten = <String>[];
    tabs.onForget = forgotten.add;
    tabs.newTab();
    final draft = tabs.draftId!;
    expect(tabs.resolve(showTabs: false)!.id, draft);
    tabs.discardDraft(draft);
    expect(tabs.draftId, isNull);
    expect(forgotten, [draft]);
  });

  test('closing a tab can be undone by url', () async {
    build(_two);
    await tabs.restore();
    tabs.resolve(showTabs: false);
    final forgotten = <String>[];
    tabs.onForget = forgotten.add;

    final closed = (await tabs.closeSessions(['user::web3']))!;
    expect(closed.failed, isFalse);
    expect(closed.restorable, {'user::web3': 'https://a.dev/'});
    expect(closed.previousId, 'user::web3');
    expect(forgotten, ['user::web3']);
    expect(
      manager.sessionInfos.map((i) => i.id),
      isNot(contains('user::web3')),
    );

    final restored = tabs.reopenClosed(closed);
    expect(restored, 'user::web8');
    expect(manager.lastUrlOf('user::web8'), 'https://a.dev/');
  });

  test('the last close is kept for the ↶ button until it is undone', () async {
    build(_two);
    await tabs.restore();
    tabs.resolve(showTabs: false);
    expect(tabs.lastClosed, isNull);

    final closed = (await tabs.closeSessions(['user::web7']))!;
    expect(tabs.lastClosed, same(closed));

    tabs.reopenClosed(closed);
    expect(tabs.lastClosed, isNull);
  });

  test('drafts without a page are not undoable', () async {
    build();
    await tabs.restore();
    expect(await tabs.closeSessions(['user::nothing']), isNotNull);
    expect(tabs.lastClosed, isNull);
  });

  test('agent tabs are watched until the user claims them', () async {
    build();
    await tabs.restore();
    expect(tabs.isWatching('conv1::main'), isTrue);
    expect(tabs.isWatching('user::web1'), isFalse);
    expect(tabs.titleOf('conv1::main'), '智能体 · main');
  });
}
