import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart' show ChangeNotifier;

import '../models/browser_exception.dart';
import 'browser_session.dart';

/// 调用类别：决定接管暂停与"超时后先观察"纪律如何生效。
enum BrowserCallKind {
  /// 只读观察（read/snapshot_dom/snapshot/wait/currentUrl）：
  /// 用户主导时仍允许；成功后解除"需先观察"状态。
  observation,

  /// 改页面状态（click/input/select/run）：用户主导时拒绝；
  /// "需先观察"状态下拒绝；超时则进入"需先观察"状态。
  mutation,

  /// 导航（open）：用户主导时拒绝；可作为恢复手段，成功后解除
  /// "需先观察"状态。
  navigation,
}

/// 会话工厂（可注入 mock，测试无需 WebView）。
typedef SessionFactory = BrowserSession Function();

/// 会话所有权。非 agent 所有时为真暂停：agent 只能观察，
/// 导航/交互一律拒绝，直到用户在共驾页点「交回给智能体」。
enum SessionOwnership {
  /// agent 主导。
  agent,

  /// agent 已交给用户（登录/验证码等），等用户完成；会话不参与
  /// 空闲释放/LRU 回收。
  delegatedToUser,

  /// 用户主导。仅独立浏览的后台标签可按 URL 休眠。
  user,
}

/// 单个会话的状态快照（UI/诊断用）。
class BrowserSessionInfo {
  const BrowserSessionInfo({
    required this.id,
    required this.ownership,
    required this.alive,
    this.handOffNote,
    this.handOffUrl,
  });

  final String id;
  final SessionOwnership ownership;
  final bool alive;

  /// handOff 时 agent 留给用户的说明/当时页面 URL。
  final String? handOffNote;
  final String? handOffUrl;
}

/// 会话管理（升级设计 §2.4 M4d）：从"单实例忽略 sessionId"升级为
/// 真多会话池——按 id 建/复用独立 WebView（上限 [maxSessions]，LRU
/// 保留可恢复的用户标签，保护正在接管中的智能体会话）。
class BrowserSessionManager extends ChangeNotifier {
  BrowserSessionManager({
    required SessionFactory factory,
    this.idleTimeout = const Duration(minutes: 5),
    this.maxConsecutiveFailures = 2,
    this.maxSessions = 3,
    this.heartbeatAfter = const Duration(seconds: 60),
  }) : _factory = factory;

  final SessionFactory _factory;

  /// 空闲超过该时长自动释放 WebView（下次调用重建）。
  final Duration idleTimeout;

  /// 同会话连续卡死/超时次数达到该值后 dispose 重建（设计稿 §19.2：
  /// 防 WebView 本身进入坏状态）。
  final int maxConsecutiveFailures;

  /// 同时存活的 WebView 上限（移动端内存敏感）。
  final int maxSessions;

  /// 闲置超过该时长的会话在下次使用前先心跳探活，挂死则重建
  /// 并透明恢复，避免把死会话交给调用方以超时失败。
  final Duration heartbeatAfter;

  /// 缺省会话 id（工具不带 session 参数时使用）。
  static const String defaultSessionId = 'default';

  /// 标签展示顺序独立于最近使用时间。
  final LinkedHashMap<String, _SessionEntry> _entries =
      LinkedHashMap<String, _SessionEntry>();
  bool _closed = false;
  int _usageSequence = 0;

  /// 已回收会话的最后 URL（条目被移除后仍保留，供透明恢复），
  /// 容量封顶防无限增长。
  final LinkedHashMap<String, String> _recentUrls =
      LinkedHashMap<String, String>();
  static const int _recentUrlsCap = 16;

  /// 互斥串行执行 [action]：同一会话的并发调用按提交顺序排队
  /// （子代理并行时也不会互相打断导航）；不同会话互不阻塞。
  Future<T> run<T>(
    Future<T> Function(BrowserSession session) action, {
    String? sessionId,
    BrowserCallKind kind = BrowserCallKind.observation,
  }) {
    if (_closed) {
      throw const BrowserException(BrowserErrorKind.sessionGone, '浏览器管理器已关闭');
    }
    final id = _normalize(sessionId);
    _checkControl(_entries[id], kind);
    final entry = _entries[id] ?? _SessionEntry(id);
    // 即将新建 WebView 时先回收触底的 LRU 会话，并等回收完成再建，
    // 保证存活 WebView 数不瞬时超过 maxSessions。
    final evicted = entry.session == null && entry.pending == 0
        ? _evictIfNeeded(entry)
        : null;
    final isNew = !_entries.containsKey(id);
    _entries[id] = entry;
    entry.pending++;
    final result = entry.queue.then((_) async {
      try {
        if (evicted != null) await evicted;
        if (_closed || _entries[id] != entry) {
          throw const BrowserException(BrowserErrorKind.sessionGone, '标签已关闭');
        }
      } catch (_) {
        entry.pending--;
        rethrow;
      }
      return _runLocked(entry, action, kind);
    });
    entry.queue = result.then<void>((_) {}, onError: (_) {});
    if (isNew) notifyListeners();
    return result;
  }

  Future<T> _runLocked<T>(
    _SessionEntry entry,
    Future<T> Function(BrowserSession session) action,
    BrowserCallKind kind,
  ) async {
    entry.idleTimer?.cancel();
    try {
      // 排队期间用户可能已接管：出队时再查一次。
      _checkControl(entry, kind);
    } catch (_) {
      entry.pending--;
      rethrow;
    }
    // 崩溃/挂死的会话在交给动作前主动重建（而非等调用以诡异
    // 错误失败）：渲染进程被系统杀掉 / 心跳探针无响应都算。
    final existing = entry.session;
    if (existing != null) {
      var dead = existing.crashed;
      if (!dead &&
          entry.lastUsed != null &&
          DateTime.now().difference(entry.lastUsed!) >= heartbeatAfter) {
        dead = !await existing.isResponsive();
      }
      if (dead) await _disposeEntry(entry);
    }
    final created = entry.session == null;
    final session = entry.session ??= _factory();
    if (created) {
      if (session is HeadlessBrowserSession) _wireWindows(entry, session);
      notifyListeners();
      // 透明恢复：重建的会话预约重开上次页面（惰性，显式 open
      // 会跳过），cookie 全局共享登录态不丢；@N 需重新快照。
      final restore = entry.lastUrl ?? _recentUrls[entry.id];
      if (restore != null) session.scheduleRestore(restore);
    }
    try {
      final value = await action(session);
      entry.consecutiveFailures = 0;
      if (kind != BrowserCallKind.mutation) entry.awaitingObservation = false;
      return value;
    } on BrowserException catch (e) {
      if (kind == BrowserCallKind.mutation && _outcomeUnknown(e)) {
        entry.awaitingObservation = true;
        notifyListeners();
      }
      if (e.kind == BrowserErrorKind.navigationTimeout ||
          e.kind == BrowserErrorKind.scriptTimeout) {
        entry.consecutiveFailures++;
        if (entry.consecutiveFailures >= maxConsecutiveFailures) {
          entry.consecutiveFailures = 0;
          await _disposeEntry(entry);
        }
      }
      rethrow;
    } finally {
      entry.pending--;
      entry.lastUsed = DateTime.now();
      entry.usageOrder = ++_usageSequence;
      final liveSession = entry.session;
      if (liveSession != null) {
        entry.lastUrl = liveSession.lastUrl ?? entry.lastUrl;
      }
      _scheduleIdle(entry);
    }
  }

  /// 改动类操作超时/结果丢失：页面可能已经执行了它，结果未确认。
  static bool _outcomeUnknown(BrowserException e) =>
      e.kind == BrowserErrorKind.scriptTimeout ||
      e.kind == BrowserErrorKind.navigationTimeout ||
      (e.kind == BrowserErrorKind.internal && e.transient);

  void _checkControl(_SessionEntry? entry, BrowserCallKind kind) {
    if (entry == null || kind == BrowserCallKind.observation) return;
    if (entry.ownership != SessionOwnership.agent) {
      throw BrowserException(
        BrowserErrorKind.userControlled,
        entry.ownership == SessionOwnership.delegatedToUser
            ? '该浏览器会话已交给用户处理'
                  '${entry.handOffNote == null ? '' : '（${entry.handOffNote}）'}，'
                  '用户点「交回给智能体」之前只能观察（read/snapshot），'
                  '不能导航或交互。请等待用户，不要重试。'
            : '用户已接管该浏览器会话，智能体的导航/交互已暂停；'
                  '可以观察页面，但必须等用户交回后再操作。不要重试。',
      );
    }
    if (kind == BrowserCallKind.mutation && entry.awaitingObservation) {
      throw const BrowserException(
        BrowserErrorKind.observationRequired,
        '上一个页面操作超时，结果未确认，本次操作未发送。'
        '请先用 browser_snapshot_dom 或 browser_read 确认当前页面状态，'
        '再决定下一步；不要直接重复上一个操作（可能导致重复提交）。'
        '页面无响应时可 browser_open 重新打开。',
      );
    }
  }

  int _windowSeq = 0;

  /// 任一会话加载完一个页面（浏览历史用）。
  void Function(String sessionId, String url, String title)? onPageVisited;

  /// 任一会话触发下载。
  void Function(
    String sessionId,
    String url,
    String? fileName,
    String? mimeType,
  )?
  onDownloadRequested;

  void _wireWindows(_SessionEntry entry, HeadlessBrowserSession session) {
    session.onViewChanged = notifyListeners;
    session.onDetached = () {
      if (entry.session == session) {
        entry.lastUsed = DateTime.now();
        entry.usageOrder = ++_usageSequence;
        _scheduleIdle(entry);
      }
    };
    session.onPageLoaded = (url, title) =>
        onPageVisited?.call(entry.id, url, title);
    session.onDownload = (url, name, mime) =>
        onDownloadRequested?.call(entry.id, url, name, mime);
    session.onOpenWindow = (url, windowId) =>
        _openWindow(entry, session, url, windowId);
    session.onCloseWindow = () {
      // 只有弹窗响应 window.close()；普通标签由用户在界面关闭。
      if (entry.popupParentId != null) unawaited(closeSession(entry.id));
    };
  }

  /// 页面弹出的新窗口：在同一对话作用域下新开一个弹窗会话，用原生
  /// windowId 承接（window.opener / postMessage / OAuth 回传保留）。
  /// 必须同步建好条目并立刻创建 WebView——页面那边在等这个窗口，
  /// 不能排进可能被阻塞的会话队列。
  bool _openWindow(
    _SessionEntry parent,
    HeadlessBrowserSession parentSession,
    String? url,
    int windowId,
  ) {
    if (_closed || _occupied >= maxSessions) return false;
    final i = parent.id.indexOf('::');
    final scope = i < 0 ? '' : parent.id.substring(0, i + 2);
    String id;
    do {
      id = '${scope}tab${++_windowSeq}';
    } while (_entries.containsKey(id));
    final entry = _SessionEntry(id)
      ..popupParentId = parent.id
      ..lastUrl = url
      ..lastUsed = DateTime.now()
      // 弹窗通常是登录/授权：继承父会话的主导方，用户接管中的弹窗
      // 智能体同样不能操作。
      ..ownership = parent.ownership;
    final popup = HeadlessBrowserSession(
      urlPolicy: parentSession.urlPolicy,
      windowId: windowId,
    );
    entry.session = popup;
    _wireWindows(entry, popup);
    _entries[id] = entry;
    notifyListeners();
    unawaited(
      popup.attachPopup(url).catchError((Object _) {
        unawaited(closeSession(id));
      }),
    );
    return true;
  }

  /// 父会话仍存活的弹窗不参与回收（回收会断开 opener 关系）。
  bool _isAttachedPopup(_SessionEntry entry) {
    final parent = entry.popupParentId;
    return parent != null && _entries[parent]?.session != null;
  }

  /// 用户在界面上关闭标签：等该会话手头的操作结束后释放并移除。
  Future<void> closeSession(String id) async {
    final entry = _entries[id];
    if (entry == null) return;
    entry.ownership = SessionOwnership.agent;
    final done = entry.queue.then((_) => _disposeEntry(entry));
    entry.queue = done.then<void>((_) {}, onError: (_) {});
    await done;
    if (_entries[id] == entry) _entries.remove(id);
    _recentUrls.remove(id);
    notifyListeners();
  }

  /// 恢复用户上次开着的标签：只建条目（用户主导、记住 URL），不建
  /// WebView——用户切到该标签时再按 [lastUrlOf] 打开，避免启动时一次
  /// 加载所有页面。已存在的 id 跳过。
  void restoreUserSession(String id, String url) {
    if (_closed || _entries.containsKey(id)) return;
    _entries[id] = _SessionEntry(id)
      ..ownership = SessionOwnership.user
      ..lastUrl = url;
    notifyListeners();
  }

  /// 会话最后已知 URL（存活时取页面当前 URL，回收后取记录值）。
  String? lastUrlOf(String id) {
    final entry = _entries[id];
    if (entry == null) return _recentUrls[id];
    return entry.session?.lastUrl ?? entry.lastUrl ?? _recentUrls[id];
  }

  /// 该会话是否处于"超时后需先观察"状态（UI/诊断用）。
  bool requiresObservation(String? sessionId) =>
      _entries[_normalize(sessionId)]?.awaitingObservation ?? false;

  int get _occupied =>
      _entries.values.where((e) => e.session != null || e.pending > 0).length;

  bool _canRelease(_SessionEntry e) {
    if (e.session == null ||
        e.pending > 0 ||
        e.session!.visibleAttached ||
        _isAttachedPopup(e) ||
        _entries.values.any(
          (child) => child.popupParentId == e.id && child.session != null,
        )) {
      return false;
    }
    if (e.ownership == SessionOwnership.agent) return true;
    final url = lastUrlOf(e.id);
    return e.ownership == SessionOwnership.user &&
        e.id.startsWith('user::') &&
        url != null &&
        (url.startsWith('https://') || url.startsWith('http://'));
  }

  void _scheduleIdle(_SessionEntry entry) {
    entry.idleTimer?.cancel();
    if (_closed ||
        entry.session == null ||
        entry.pending > 0 ||
        entry.ownership != SessionOwnership.agent) {
      return;
    }
    entry.idleTimer = Timer(idleTimeout, () {
      if (!_closed && _canRelease(entry)) unawaited(_disposeEntry(entry));
    });
  }

  Future<void> releaseBackgroundSessions() async {
    for (final entry in _entries.values.toList()) {
      if (!_closed && _canRelease(entry)) await _disposeEntry(entry);
    }
  }

  /// 只查不建：所有权/交接类操作不应为不存在的会话创建幽灵条目。
  _SessionEntry? _existingEntry(String? sessionId) =>
      _entries[_normalize(sessionId)];

  /// 在新标签创建前等待旧实例释放，保留用户标签的 URL 和展示顺序。
  Future<void>? _evictIfNeeded(_SessionEntry about) {
    if (_occupied < maxSessions) return null;
    final candidates =
        _entries.values.where((e) => e != about && _canRelease(e)).toList()
          ..sort((a, b) => a.usageOrder.compareTo(b.usageOrder));
    if (candidates.isNotEmpty) {
      final entry = candidates.first;
      final disposed = _disposeEntry(entry);
      entry.queue = disposed.then<void>((_) {}, onError: (_) {});
      return disposed;
    }
    throw BrowserException(
      BrowserErrorKind.sessionLimit,
      '浏览器会话数已达上限（$maxSessions）且均在用户控制/查看中，'
      '无法新建；可等用户交回或复用现有会话',
    );
  }

  /// agent 把会话交给用户（登录/验证码/滑块等）：标记主导方并提醒
  /// 用户去共驾页操作；不限制 agent 后续调用（宽松共驾）。
  void handOff(String? sessionId, {String? note, String? url}) {
    final entry = _existingEntry(sessionId);
    if (entry == null) return; // 从未用过的会话无可交接，不建幽灵条目。
    entry.ownership = SessionOwnership.delegatedToUser;
    entry.handOffNote = note;
    entry.handOffUrl = url;
    entry.idleTimer?.cancel();
    entry.idleTimer = null;
    notifyListeners();
  }

  /// 收回会话控制权（用户确认后由工具层调用；用户也可在 UI 主动交回）。
  void takeOver(String? sessionId) {
    final entry = _existingEntry(sessionId);
    if (entry == null) return;
    entry.ownership = SessionOwnership.agent;
    entry.handOffNote = null;
    entry.handOffUrl = null;
    _scheduleIdle(entry);
    notifyListeners();
  }

  /// 用户从 UI 主动接管会话（对应 [SessionOwnership.user]）。
  void userClaim(String? sessionId) {
    final entry = _existingEntry(sessionId);
    if (entry == null) return;
    entry.ownership = SessionOwnership.user;
    entry.idleTimer?.cancel();
    entry.idleTimer = null;
    notifyListeners();
  }

  /// 取已存在的会话实例（不创建；共驾页可见挂载用）。
  BrowserSession? peekSession(String? sessionId) =>
      _entries[_normalize(sessionId)]?.session;

  /// 会话所有权（不存在的会话视为 agent 拥有——首次使用即创建）。
  SessionOwnership ownershipOf(String? sessionId) =>
      _entries[_normalize(sessionId)]?.ownership ?? SessionOwnership.agent;

  /// 交接备注（handOff 时 agent 留给用户的说明）。
  String? handOffNoteOf(String? sessionId) =>
      _entries[_normalize(sessionId)]?.handOffNote;

  /// 当前所有会话的状态快照（UI/诊断用）。
  List<BrowserSessionInfo> get sessionInfos => _entries.values
      .map(
        (e) => BrowserSessionInfo(
          id: e.id,
          ownership: e.ownership,
          alive: e.session != null && !e.session!.disposed,
          handOffNote: e.handOffNote,
          handOffUrl: e.handOffUrl,
        ),
      )
      .toList();

  static String _normalize(String? sessionId) {
    final id = sessionId?.trim() ?? '';
    return id.isEmpty ? defaultSessionId : id;
  }

  Future<void> _disposeEntry(_SessionEntry entry) async {
    entry.idleTimer?.cancel();
    entry.idleTimer = null;
    final session = entry.session;
    entry.session = null;
    // 回收前保存最后 URL，下次使用时透明恢复（条目被移除也能从
    // [_recentUrls] 找回）。
    final lastUrl = session?.lastUrl ?? entry.lastUrl;
    if (lastUrl != null) {
      entry.lastUrl = lastUrl;
      _recentUrls.remove(entry.id);
      _recentUrls[entry.id] = lastUrl;
      while (_recentUrls.length > _recentUrlsCap) {
        _recentUrls.remove(_recentUrls.keys.first);
      }
    }
    // 无特殊状态且无排队调用的条目直接移除，避免 _entries 只增不减
    //（共驾页会话列表无限累积）。
    if (!_closed &&
        entry.pending == 0 &&
        entry.ownership == SessionOwnership.agent &&
        _entries[entry.id] == entry) {
      _entries.remove(entry.id);
    }
    if (session != null) {
      await session.close();
      notifyListeners();
    }
  }

  /// 是否存在存活的 WebView（测试/诊断用）。
  bool get hasLiveSession =>
      _entries.values.any((e) => e.session != null && !e.session!.disposed);

  /// App 退出/引擎停止时调用：释放所有 WebView 并拒绝后续调用。
  Future<void> closeAll() async {
    _closed = true;
    for (final entry in _entries.values.toList()) {
      await _disposeEntry(entry);
    }
    _entries.clear();
  }
}

class _SessionEntry {
  _SessionEntry(this.id);

  final String id;
  BrowserSession? session;
  Future<void> queue = Future<void>.value();
  Timer? idleTimer;

  /// 已排队/执行中的调用数：>0 时不从 [_entries] 移除，防止后续
  /// 排队调用在孤儿条目上重建会话。
  int pending = 0;
  int usageOrder = 0;
  int consecutiveFailures = 0;
  bool awaitingObservation = false;

  /// 弹窗会话的父会话 id（普通会话为 null）。
  String? popupParentId;
  SessionOwnership ownership = SessionOwnership.agent;
  String? handOffNote;
  String? handOffUrl;

  /// 最后一次已知页面 URL（回收后透明恢复用）。
  String? lastUrl;

  /// 最后一次调用完成时间（心跳探活阈值用）。
  DateTime? lastUsed;
}
