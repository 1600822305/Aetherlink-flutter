// 内置浏览器页（布局参考 kelivo）。实时渲染智能体正在用的同一个 WebView
// （headless 转可见 + keepAlive）。旁观不改变控制权，只有明确接管或智能体
// 主动交接后才能操作同一页。
//
// 分工：状态和业务在 application/ 的 BrowserController；本页只持有它、管理
// 输入焦点与界面开关，并处理需要 BuildContext 的弹窗、提示和返回键；摆放交给
// layouts/ 下的手机 / 宽屏布局，二者通过 BrowserChrome 回调本页。

import 'dart:async';

import 'package:aetherlink_browser/aetherlink_browser.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_controller.dart';
import 'package:aetherlink_flutter/features/browser/application/browser_providers.dart';
import 'package:aetherlink_flutter/features/browser/application/browser_view.dart';
import 'package:aetherlink_flutter/features/browser/presentation/dialogs/search_engine_sheet.dart';
import 'package:aetherlink_flutter/features/browser/presentation/layouts/browser_mobile_layout.dart';
import 'package:aetherlink_flutter/features/browser/presentation/layouts/browser_wide_layout.dart';
import 'package:aetherlink_flutter/features/browser/presentation/library/library_sheet.dart';
import 'package:aetherlink_flutter/features/browser/presentation/menu/browser_menu_sheet.dart';
import 'package:aetherlink_flutter/features/browser/presentation/pages/browser_chrome.dart';
import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_theme.dart';
import 'package:aetherlink_flutter/shared/widgets/app_confirm_dialog.dart';
import 'package:aetherlink_flutter/shared/widgets/app_toast.dart';

class BrowserPage extends StatelessWidget {
  const BrowserPage({super.key, this.previewPath});

  /// 从工具结果缩略图进入时的缩略图路径，用来定位产生它的会话。
  final String? previewPath;

  @override
  Widget build(BuildContext context) => Theme(
    data: browserTheme(Theme.of(context)),
    child: _BrowserBody(previewPath: previewPath),
  );
}

class _BrowserBody extends ConsumerStatefulWidget {
  const _BrowserBody({this.previewPath});

  final String? previewPath;

  @override
  ConsumerState<_BrowserBody> createState() => _BrowserBodyState();
}

class _BrowserBodyState extends ConsumerState<_BrowserBody>
    implements BrowserChrome {
  late final BrowserController _browser;
  final TextEditingController _address = TextEditingController();
  final FocusNode _addressFocus = FocusNode();
  final ValueNotifier<double> _progress = ValueNotifier<double>(1);
  bool _compact = false;
  int _scrollAnchor = 0;
  bool _editing = false;
  bool _showTabs = false;
  bool _exiting = false;

  @override
  void initState() {
    super.initState();
    _browser = BrowserController(
      manager: ref.read(browserSessionManagerProvider),
      repository: ref.read(userTabRepositoryProvider),
    );
    _browser.navigation.onError = (message) {
      if (mounted) AppToast.error(context, message);
    };
    _addressFocus.addListener(_onAddressFocus);
    unawaited(_restore());
  }

  @override
  void dispose() {
    _addressFocus.removeListener(_onAddressFocus);
    _browser.dispose();
    _address.dispose();
    _addressFocus.dispose();
    _progress.dispose();
    super.dispose();
  }

  Future<void> _restore() async {
    final released = await _browser.restore(previewPath: widget.previewPath);
    if (mounted && released) {
      AppToast.info(context, '这一步的浏览器会话已释放，无法查看实时页面');
    }
  }

  // ---------------------------------------------------------------- 构建

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _browser.listenable,
      builder: (context, _) {
        final view = _browser.tabs.resolve(showTabs: _showTabs);
        if (view == null) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        _applyView(view);
        final wide = MediaQuery.sizeOf(context).width >= kBrowserWideBreakpoint;
        return PopScope(
          canPop: _exiting,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) unawaited(_handleBack());
          },
          child: wide
              ? BrowserWideLayout(chrome: this, view: view)
              : BrowserMobileLayout(chrome: this, view: view),
        );
      },
    );
  }

  /// 换了展示的标签/会话：重置工具条，并在帧后同步地址栏与前进后退状态
  /// （构建期间不能改 controller / notifier，会在 build 中触发重建）。
  void _applyView(BrowserView view) {
    if (view.needsReopen) _browser.navigation.reopenIfNeeded(view.id);
    if (!view.isFresh) return;
    _browser.navigation.resetHistory();
    _compact = false;
    _scrollAnchor = 0;
    final id = view.id;
    final session = view.session;
    final text = view.isHome ? '' : _browser.tabs.urlOf(id) ?? '';
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final tabs = _browser.tabs;
      if (!mounted || tabs.currentId != id || tabs.shownSession != session) {
        return;
      }
      if (!_addressFocus.hasFocus) _address.text = text;
      _progress.value = 1;
      if (session != null) {
        unawaited(_browser.navigation.syncNavigation(session));
      }
    });
  }

  void _onAddressFocus() {
    final focused = _addressFocus.hasFocus;
    if (focused) {
      final tabs = _browser.tabs;
      final id = tabs.currentId;
      _address.text = id == null || tabs.homeId == id
          ? ''
          : (tabs.urlOf(id) ?? '');
      _address.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _address.text.length,
      );
    }
    if (focused != _editing) setState(() => _editing = focused);
  }

  Future<void> _handleBack() async {
    if (_showTabs) {
      closeTabSwitcher();
      return;
    }
    if (_addressFocus.hasFocus) {
      _addressFocus.unfocus();
      return;
    }
    final tabs = _browser.tabs;
    if (tabs.homeId != null && tabs.homeId == tabs.currentId) {
      tabs.leaveHome();
      return;
    }
    final id = tabs.currentId;
    final s = tabs.shownSession;
    if (id != null &&
        !tabs.isWatching(id) &&
        s != null &&
        _browser.navigation.canBack) {
      await userAction(id, s.goBack);
      return;
    }
    if (mounted) exit();
  }

  // ---------------------------------------------------------------- 契约：状态

  @override
  BrowserController get browser => _browser;

  @override
  TextEditingController get address => _address;

  @override
  FocusNode get addressFocus => _addressFocus;

  @override
  ValueNotifier<double> get progress => _progress;

  @override
  bool get isEditing => _editing;

  @override
  bool get isCompact => _compact;

  @override
  bool get isShowingTabs => _showTabs;

  // ---------------------------------------------------------------- 契约：标签

  @override
  void expandToolbar() => setState(() => _compact = false);

  /// 真正退出浏览器页（PopScope 默认拦截返回键用于网页后退）。
  @override
  void exit() {
    setState(() => _exiting = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).maybePop();
    });
  }

  @override
  void goHome(BrowserView view) {
    _addressFocus.unfocus();
    final tabs = _browser.tabs;
    if (view.id == tabs.draftId || view.id == tabs.homeId) return;
    setState(() {
      _compact = false;
      _address.clear();
    });
    tabs.goHome(view.id);
  }

  @override
  void leaveHome() => _browser.tabs.leaveHome();

  @override
  void newTab() {
    _addressFocus.unfocus();
    _setShowTabs(false);
    _address.clear();
    _browser.tabs.newTab();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _browser.tabs.draftId != null) {
        _addressFocus.requestFocus();
      }
    });
  }

  @override
  void selectTab(String id) {
    _addressFocus.unfocus();
    _setShowTabs(false);
    _browser.tabs.select(id);
  }

  @override
  Future<void> closeTab(String id) async {
    final tabs = _browser.tabs;
    if (tabs.isWatching(id)) {
      explainPreview();
      return;
    }
    if (id == tabs.draftId) {
      tabs.discardDraft(id);
      return;
    }
    await _closeSessions([id]);
  }

  @override
  Future<void> closePersonalTabs(BrowserView view) async {
    final ids = [
      for (final t in view.tabs)
        if (t.isOpened && t.isUserTab) t.id,
    ];
    if (ids.isEmpty) return;
    final confirmed = await showAppConfirmDialog(
      context,
      title: '关闭 ${ids.length} 个个人标签？',
      message: '智能体标签不受影响。撤销只能恢复网址，不能恢复表单内容。',
      confirmLabel: '关闭',
    );
    if (mounted && confirmed) await _closeSessions(ids);
  }

  Future<void> _closeSessions(List<String> ids) async {
    final closed = await _browser.tabs.closeSessions(ids);
    if (closed == null || !mounted) return;
    if (closed.failed) {
      AppToast.error(context, '部分标签未能关闭');
      return;
    }
    if (closed.restorable.isEmpty) return;
    AppToast.info(
      context,
      '已关闭 ${closed.count} 个标签',
      duration: const Duration(seconds: 4),
      action: AppToastAction(
        label: '撤销',
        onPressed: () {
          if (!mounted) return;
          final restore = _browser.tabs.reopenClosed(closed);
          if (restore != null) selectTab(restore);
        },
      ),
    );
  }

  @override
  void openTabs() {
    _addressFocus.unfocus();
    _setShowTabs(true);
    _browser.previews.captureAll(_browser.tabs.currentId);
  }

  @override
  void closeTabSwitcher() => _setShowTabs(false);

  void _setShowTabs(bool value) {
    _browser.previews.isActive = value;
    if (_showTabs != value) setState(() => _showTabs = value);
  }

  // ---------------------------------------------------------------- 契约：菜单

  @override
  void showMenu(BrowserView view) =>
      showBrowserMenuSheet(context, chrome: this, view: view);

  @override
  void openLibrary(int tab) {
    showBrowserLibrarySheet(
      context,
      initialTab: tab,
      onOpen: (url) =>
          go(_browser.tabs.currentId ?? _browser.tabs.newUserTabId(), url),
    );
  }

  @override
  Future<void> chooseSearchEngine() async {
    final search = _browser.search;
    final next = await showSearchEngineSheet(context, current: search.engine);
    if (!mounted || next == null) return;
    try {
      await search.select(next);
      if (!mounted) return;
      setState(() {});
      if (search.engine == next) {
        AppToast.success(context, '默认搜索：${next.label}');
      } else {
        AppToast.error(context, '搜索设置保存失败');
      }
    } catch (_) {
      if (mounted) AppToast.error(context, '搜索设置保存失败');
    }
  }

  @override
  Future<void> clearCache() async {
    final confirmed = await showAppConfirmDialog(
      context,
      title: '清除网页缓存？',
      message: '清除所有浏览器标签共享的网络资源缓存和图标缓存，不删除书签、浏览历史或 Cookie。',
      confirmLabel: '清除',
    );
    if (!mounted || !confirmed) return;
    try {
      await _browser.clearCache();
      if (!mounted) return;
      setState(() {});
      AppToast.success(context, '网页缓存已清除');
    } catch (_) {
      if (mounted) AppToast.error(context, '当前平台无法清除网页缓存');
    }
  }

  // ---------------------------------------------------------------- 契约：网页

  @override
  void explainPreview() => AppToast.info(context, '正在旁观，操作网页请先点「接管」');

  @override
  Future<void> userAction(String id, Future<void> Function() action) async {
    if (_browser.tabs.isWatching(id)) {
      explainPreview();
      return;
    }
    try {
      await action();
    } catch (_) {
      if (mounted && _browser.tabs.currentId == id) {
        AppToast.error(context, '网页操作失败，请重新加载');
      }
    }
  }

  @override
  Future<void> go(String id, String input) =>
      _browser.navigation.go(id, input, onAccepted: _addressFocus.unfocus);

  @override
  Future<void> tryHttp(String id, Uri target) async {
    final confirmed = await showAppConfirmDialog(
      context,
      title: '使用未加密连接？',
      message: '将使用 HTTP 打开 ${target.host}。传输内容可能被查看或修改，请勿输入密码、银行卡号等敏感信息。',
      confirmLabel: '使用 HTTP',
    );
    if (mounted &&
        confirmed &&
        _browser.navigation.acceptsHttpFallback(id, target)) {
      await go(id, target.toString());
    }
  }

  @override
  Future<void> stopLoading(HeadlessBrowserSession session) async {
    await session.stopLoading();
    if (mounted && _browser.tabs.shownSession == session) _progress.value = 1;
  }

  @override
  void onPageScroll(int y) {
    if (_editing ||
        _showTabs ||
        MediaQuery.sizeOf(context).width >= kBrowserWideBreakpoint) {
      return;
    }
    final delta = y - _scrollAnchor;
    if (y > 0 && delta.abs() < 64) return;
    _scrollAnchor = y;
    final compact = y > 100 && delta > 0;
    if (_compact != compact) setState(() => _compact = compact);
  }

  /// 标题只在多窗口卡片和宽屏标签条上可见，其余情况不必重建。
  @override
  void onPageTitleChanged() {
    if (mounted &&
        (_showTabs ||
            MediaQuery.sizeOf(context).width >= kBrowserWideBreakpoint)) {
      setState(() {});
    }
  }

  @override
  void onPageUrlChanged(
    BrowserView view,
    HeadlessBrowserSession session,
    String url,
  ) {
    _browser.previews.invalidate(view.id);
    unawaited(_browser.navigation.syncNavigation(session));
    if (_browser.tabs.homeId != view.id &&
        !_addressFocus.hasFocus &&
        _address.text != url) {
      _address.text = url;
    }
    _browser.tabs.scheduleSave();
    if (mounted) setState(() {});
  }
}
