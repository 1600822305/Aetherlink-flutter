import 'dart:async';

import 'package:aetherlink_browser/aetherlink_browser.dart';
import 'package:flutter/foundation.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_url_format.dart';
import 'package:aetherlink_flutter/features/browser/application/browser_view.dart';
import 'package:aetherlink_flutter/features/browser/domain/entities/user_tab_snapshot.dart';
import 'package:aetherlink_flutter/features/browser/domain/repositories/user_tab_repository.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/browser/browser_tool.dart';

const String _kUserTabStem = '${kUserTabPrefix}web';

/// 一次关闭标签的结果，供"撤销"恢复网址。
class ClosedTabs {
  const ClosedTabs({
    required this.count,
    required this.restorable,
    required this.previousId,
    this.failed = false,
  });

  final int count;

  /// 可恢复的用户标签：旧 id → 网址（只记 http/https）。撤销只能恢复网址，
  /// 不能恢复表单内容。
  final Map<String, String> restorable;

  /// 关闭前正在看的标签，撤销后重新选中它的替身。
  final String? previousId;
  final bool failed;
}

/// 标签列表与选中状态：恢复/持久化用户标签，新建、切换、关闭、撤销，并在每帧
/// 解析出要展示的 [BrowserView]。
class BrowserTabsController extends ChangeNotifier {
  BrowserTabsController({
    required this.manager,
    required UserTabRepository repository,
  }) : _repository = repository {
    manager.addListener(scheduleSave);
  }

  final BrowserSessionManager manager;
  final UserTabRepository _repository;

  /// 关闭标签时通知其他控制器丢弃它的导航/预览状态。
  void Function(String id)? onForget;

  final Set<String> _closing = {};
  String? _selectedId;
  String? _draftId;
  String? _homeId;
  String? _currentId;
  String? _shownId;
  HeadlessBrowserSession? _shownSession;
  int _userTabSeq = 0;
  ClosedTabs? _lastClosed;
  Timer? _saveTimer;
  bool _restored = false;
  bool _disposed = false;

  bool get isRestored => _restored;
  String? get currentId => _currentId;

  /// 用户新开、尚未加载页面的标签（显示起始页）。
  String? get draftId => _draftId;
  String? get homeId => _homeId;

  /// 上一帧实际渲染的会话；异步回调据此判断结果是否已过期。
  HeadlessBrowserSession? get shownSession => _shownSession;

  /// 最近一次可撤销的关闭，多窗口底栏的 ↶ 用它恢复；恢复后清空。只记最近
  /// 一次，与小米浏览器一致。
  ClosedTabs? get lastClosed => _lastClosed;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  // ------------------------------------------------------------ 持久化

  /// 恢复上次的用户标签。[previewPath] 是工具结果里的缩略图时，优先选中产生
  /// 它的会话；该会话已经释放时返回 true，页面据此提示无法查看实时页面。
  /// [sessionId] 指定直接打开的会话（话题页「去处理」），优先级最高。
  Future<bool> restore({String? previewPath, String? sessionId}) async {
    final saved = await _repository.load();
    if (_disposed) return false;
    for (final tab in saved.tabs) {
      manager.restoreUserSession(tab.id, tab.url);
      final n = int.tryParse(tab.id.replaceFirst(_kUserTabStem, ''));
      if (n != null && n > _userTabSeq) _userTabSeq = n;
    }
    final selected =
        sessionId ??
        (previewPath == null
            ? saved.selectedId
            : browserSessionForPreview(previewPath));
    _restored = true;
    if (selected != null && manager.sessionInfos.any((i) => i.id == selected)) {
      _selectedId = selected;
      _draftId = null;
      _shownId = null;
    } else if (previewPath != null) {
      _draftId = newUserTabId();
    }
    _notify();
    return previewPath != null && _draftId != null;
  }

  /// 恢复完成前不覆盖旧文件。
  void scheduleSave() {
    if (!_restored || _disposed) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 500), saveNow);
  }

  void saveNow() {
    final tabs = <SavedUserTab>[
      for (final info in manager.sessionInfos)
        if (isUserTabId(info.id))
          if (manager.lastUrlOf(info.id) case final url?
              when url.isNotEmpty && url != 'about:blank')
            SavedUserTab(id: info.id, url: url),
    ];
    final selected = _selectedId;
    unawaited(
      _repository.save(
        UserTabSnapshot(
          tabs: tabs,
          selectedId: selected != null && tabs.any((t) => t.id == selected)
              ? selected
              : null,
        ),
      ),
    );
  }

  // ------------------------------------------------------------ 查询

  String newUserTabId() {
    final used = manager.sessionInfos.map((i) => i.id).toSet();
    String id;
    do {
      id = '$_kUserTabStem${++_userTabSeq}';
    } while (used.contains(id));
    return id;
  }

  HeadlessBrowserSession? liveSession(String? id) {
    if (id == null) return null;
    final session = manager.peekSession(id);
    if (session is! HeadlessBrowserSession || session.disposed) return null;
    return session;
  }

  String? urlOf(String id) => liveSession(id)?.lastUrl ?? manager.lastUrlOf(id);

  String titleOf(String id) {
    final title = liveSession(id)?.lastTitle;
    if (title != null && title.isNotEmpty) return title;
    final host = browserHostOf(urlOf(id));
    if (host.isNotEmpty) return host;
    return isUserTabId(id) ? '新标签' : '智能体 · ${browserSessionLabel(id)}';
  }

  /// 智能体正在主导的标签：用户只能旁观。
  bool isWatching(String id) =>
      !isUserTabId(id) && manager.ownershipOf(id) == SessionOwnership.agent;

  /// 解析当前帧要展示的标签。[showTabs] 为 true 时不触发恢复标签的加载
  /// （多窗口里只是浏览缩略图）。
  BrowserView? resolve({required bool showTabs}) {
    if (!_restored) return null;
    final infos = manager.sessionInfos
        .where((i) => !_closing.contains(i.id))
        .toList();
    final draft = _draftId;
    String id;
    BrowserSessionInfo? info;
    if (draft != null && !infos.any((i) => i.id == draft)) {
      id = draft;
    } else if (infos.isEmpty) {
      _draftId = newUserTabId();
      id = _draftId!;
    } else {
      info = infos.firstWhere(
        (i) => i.id == _selectedId,
        orElse: () => infos.firstWhere(
          (i) => i.ownership == SessionOwnership.delegatedToUser,
          orElse: () => infos.last,
        ),
      );
      id = info.id;
    }
    if (_homeId != id) _homeId = null;
    final live = liveSession(id);
    final home = _homeId == id;
    final session = !home && live != null && live.isReady && !live.crashed
        ? live
        : null;
    final fresh = _shownId != id || _shownSession != session;
    if (fresh) {
      _shownId = id;
      _shownSession = session;
    }
    _currentId = id;
    final currentDraft = _draftId;
    return BrowserView(
      id: id,
      info: info,
      session: session,
      isHome: home,
      isFresh: fresh,
      needsReopen: !home && info != null && live == null && !showTabs,
      tabs: [
        for (final i in infos) BrowserTab(i.id, i),
        if (currentDraft != null && !infos.any((i) => i.id == currentDraft))
          BrowserTab(currentDraft, null),
      ],
    );
  }

  // ------------------------------------------------------------ 操作

  void goHome(String id) {
    if (id == _draftId || id == _homeId) return;
    _selectedId = id;
    _homeId = id;
    _shownId = null;
    _notify();
  }

  void leaveHome() {
    _homeId = null;
    _shownId = null;
    _notify();
  }

  void newTab() {
    _homeId = null;
    _draftId = newUserTabId();
    _selectedId = _draftId;
    _shownId = _draftId;
    _notify();
  }

  void select(String id) {
    _homeId = null;
    if (id != _draftId) _draftId = null;
    _selectedId = id;
    _notify();
    scheduleSave();
  }

  /// 在新的草稿标签里打开（旁观时输入网址不打断智能体）。
  String openDraft() {
    final id = newUserTabId();
    _draftId = id;
    _notify();
    return id;
  }

  void discardDraft(String id) {
    if (id != _draftId) return;
    onForget?.call(id);
    _draftId = null;
    _notify();
  }

  /// 草稿的会话条目在首次导航时才建：建好后标记为用户主导（不被回收、
  /// 智能体不能动），并切过去。
  void adoptDraft(String id) {
    manager.userClaim(id);
    _draftId = null;
    _selectedId = id;
    _shownId = null;
    _notify();
  }

  /// 关闭会话。返回 null 表示这些标签已经在关闭中。
  Future<ClosedTabs?> closeSessions(List<String> ids) async {
    final closing = ids.where(_closing.add).toList();
    if (closing.isEmpty) return null;
    final previous = _currentId;
    final restorable = <String, String>{};
    for (final id in closing) {
      final url = urlOf(id);
      if (isUserTabId(id) && url != null && url.startsWith('http')) {
        restorable[id] = url;
      }
      onForget?.call(id);
    }
    if (closing.contains(_homeId)) _homeId = null;
    if (closing.contains(_selectedId)) _selectedId = null;
    _notify();
    try {
      await Future.wait(closing.map(manager.closeSession));
    } catch (_) {
      return ClosedTabs(
        count: closing.length,
        restorable: const {},
        previousId: previous,
        failed: true,
      );
    } finally {
      _closing.removeAll(closing);
      _notify();
    }
    final closed = ClosedTabs(
      count: closing.length,
      restorable: restorable,
      previousId: previous,
    );
    if (restorable.isNotEmpty) _lastClosed = closed;
    return closed;
  }

  /// 撤销关闭：按网址重建标签。返回应重新选中的标签 id。
  String? reopenClosed(ClosedTabs closed) {
    if (identical(_lastClosed, closed)) _lastClosed = null;
    String? restore;
    for (final entry in closed.restorable.entries) {
      final id = newUserTabId();
      manager.restoreUserSession(id, entry.value);
      if (entry.key == closed.previousId) restore = id;
    }
    scheduleSave();
    _notify();
    return restore;
  }

  @override
  void dispose() {
    _disposed = true;
    manager.removeListener(scheduleSave);
    _saveTimer?.cancel();
    if (_restored) saveNow();
    super.dispose();
  }
}
