import 'dart:async';

import 'package:aetherlink_browser/aetherlink_browser.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_address_controller.dart';
import 'package:aetherlink_flutter/features/browser/application/browser_tabs_controller.dart';
import 'package:aetherlink_flutter/features/browser/application/browser_view.dart';

/// 把浏览器异常转成给用户看的一句话。
String browserErrorMessage(Object error) {
  if (error is! BrowserException) return '浏览器初始化失败，请重试';
  return switch (error.kind) {
    BrowserErrorKind.sessionLimit => '没有可用的浏览器实例，请关闭其他标签后重试',
    BrowserErrorKind.navigationTimeout => '网页加载超时，请检查网络后重试',
    _ => error.message,
  };
}

/// 页面级导航：地址栏前往、加载失败记录、HTTP 降级选项、恢复标签的懒加载，
/// 以及当前页能否前进后退。
class BrowserNavigationController extends ChangeNotifier {
  BrowserNavigationController({required this.tabs, required this.search});

  final BrowserTabsController tabs;
  final BrowserAddressController search;

  /// 当前标签导航失败、但页面本身还能用时的提示（页面用 toast 展示）。
  ValueChanged<String>? onError;

  final Map<String, ({String url, String message})> _errors = {};
  final Map<String, Uri> _httpOptions = {};
  final Map<String, Completer<void>> _navigations = {};
  final Set<String> _reopening = {};
  int _navigationRequest = 0;
  bool _canBack = false;
  bool _canForward = false;
  bool _disposed = false;

  bool get canBack => _canBack;
  bool get canForward => _canForward;

  ({String url, String message})? errorOf(String id) => _errors[id];
  bool hasError(String id) => _errors.containsKey(id);
  bool isNavigating(String id) => _navigations.containsKey(id);

  /// 切换展示的标签时在构建期重置，不触发重建。
  void resetHistory() => _canBack = _canForward = false;

  /// 标签关闭或丢弃时清掉它的全部导航状态，并让进行中的导航失效。
  void forget(String id) {
    _navigations.remove(id)?.complete();
    _errors.remove(id);
    _httpOptions.remove(id);
  }

  Future<void> syncNavigation(HeadlessBrowserSession session) async {
    if (!session.isReady || session.crashed) return;
    final request = ++_navigationRequest;
    try {
      final flags = await Future.wait([
        session.canGoBack(),
        session.canGoForward(),
      ]);
      if (_disposed ||
          tabs.shownSession != session ||
          request != _navigationRequest) {
        return;
      }
      if (_canBack == flags.first && _canForward == flags.last) return;
      _canBack = flags.first;
      _canForward = flags.last;
      notifyListeners();
    } catch (_) {
      // 切换标签时旧控制器可能已经释放。
    }
  }

  /// 恢复出来的标签首次被选中时才真正加载页面。
  void reopenIfNeeded(String id) {
    if (!isUserTabId(id) ||
        _reopening.contains(id) ||
        _errors.containsKey(id)) {
      return;
    }
    if (tabs.liveSession(id) != null) return;
    final url = tabs.manager.lastUrlOf(id);
    if (url == null || url.isEmpty) return;
    _reopening.add(id);
    SchedulerBinding.instance.addPostFrameCallback((_) async {
      try {
        if (_disposed ||
            tabs.currentId != id ||
            tabs.liveSession(id) != null ||
            _navigations.containsKey(id) ||
            tabs.homeId == id) {
          return;
        }
        await navigate(id, url);
      } finally {
        _reopening.remove(id);
        if (!_disposed) notifyListeners();
      }
    });
  }

  /// 地址栏/起始页/资料库输入。旁观中或从智能体标签的首页出发时，改在新的
  /// 用户标签里打开，不打断智能体。[onAccepted] 在输入有效时先执行（收起键盘）。
  Future<void> go(String id, String input, {VoidCallback? onAccepted}) async {
    final url = search.resolve(input);
    if (url == null) return;
    onAccepted?.call();
    if (search.isQuery(input)) unawaited(search.rememberSearch(input));
    final fromHome = tabs.homeId == id;
    if (fromHome) tabs.leaveHome();
    if (tabs.isWatching(id) || (fromHome && !isUserTabId(id))) {
      id = tabs.openDraft();
    }
    _httpOptions.remove(id);
    final option = BrowserAddressController.httpOption(input, url);
    if (option != null && isUserTabId(id)) _httpOptions[id] = option;
    await navigate(id, url);
  }

  Future<void> navigate(String id, String url) async {
    final fresh = tabs.draftId == id;
    final request = Completer<void>();
    _navigations[id]?.complete();
    _navigations[id] = request;
    _errors.remove(id);
    notifyListeners();
    try {
      final run = tabs.manager.run<void>(
        sessionId: id,
        kind: BrowserCallKind.observation,
        (s) async {
          if (request.isCompleted) return;
          if (s is HeadlessBrowserSession && isUserTabId(id)) {
            await s.open(url, superseded: request.future);
          } else {
            await s.open(url);
          }
        },
      );
      if (fresh) tabs.adoptDraft(id);
      await run;
      if (request.isCompleted) return;
      _httpOptions.remove(id);
      if (!_disposed && tabs.currentId == id) {
        final session = tabs.liveSession(id);
        if (session != null) unawaited(syncNavigation(session));
      }
    } catch (e) {
      if (_disposed || request.isCompleted) return;
      final message = browserErrorMessage(e);
      final live = tabs.liveSession(id);
      final failure = live?.loadFailure;
      // 加载失败已经由会话自己记录并显示错误页，不重复提示。
      if (failure != null &&
          e is BrowserException &&
          e.message == failure.message) {
        return;
      }
      if (failure == null && live?.isReady == true && live?.crashed == false) {
        if (tabs.currentId == id) onError?.call(message);
      } else {
        _errors[id] = (url: url, message: message);
      }
    } finally {
      if (_navigations[id] == request) {
        _navigations.remove(id);
        if (!_disposed && tabs.currentId == id) notifyListeners();
      }
    }
  }

  /// 用户手输的裸域名用 https 连不上时，提供"尝试 HTTP"。只给根路径、无端口、
  /// 无查询参数的同一主机，不转发路径或重定向目标。
  Uri? httpFallbackFor(String id) {
    final live = tabs.liveSession(id);
    final option = _httpOptions[id];
    final failed = Uri.tryParse(live?.failedUrl ?? '');
    if (live?.loadFailure != BrowserLoadFailure.connection ||
        option == null ||
        failed == null ||
        failed.scheme != 'https' ||
        option.host != failed.host ||
        failed.hasPort ||
        !(failed.path.isEmpty || failed.path == '/') ||
        failed.hasQuery) {
      return null;
    }
    return option;
  }

  /// 确认框弹出期间用户可能已经切走或重新导航，确认后再核对一次。
  bool acceptsHttpFallback(String id, Uri target) =>
      tabs.currentId == id && _httpOptions[id] == target;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
