// 内置浏览器页（界面参考小米浏览器）。实时渲染智能体正在用的同一个 WebView
// （headless 转可见 + keepAlive）。旁观不改变控制权，只有明确接管或智能体
// 主动交接后才能操作同一页。
//
// 分工：状态和业务在 application/ 的 BrowserController；本页只持有它、管理
// 输入焦点与界面开关，并处理返回键；需要确认框的操作在 BrowserPageDialogs；
// 摆放交给 layouts/ 下的手机 / 宽屏布局，二者通过 BrowserChrome 回调本页。

import 'dart:async';

import 'package:aetherlink_browser/aetherlink_browser.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_controller.dart';
import 'package:aetherlink_flutter/features/browser/application/browser_providers.dart';
import 'package:aetherlink_flutter/features/browser/application/browser_view.dart';
import 'package:aetherlink_flutter/features/browser/presentation/layouts/browser_mobile_layout.dart';
import 'package:aetherlink_flutter/features/browser/presentation/layouts/browser_wide_layout.dart';
import 'package:aetherlink_flutter/features/browser/presentation/library/library_sheet.dart';
import 'package:aetherlink_flutter/features/browser/presentation/menu/browser_menu_sheet.dart';
import 'package:aetherlink_flutter/features/browser/presentation/pages/browser_chrome.dart';
import 'package:aetherlink_flutter/features/browser/presentation/pages/browser_page_codrive.dart';
import 'package:aetherlink_flutter/features/browser/presentation/pages/browser_page_dialogs.dart';
import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_theme.dart';
import 'package:aetherlink_flutter/shared/widgets/app_toast.dart';

class BrowserPage extends StatelessWidget {
  const BrowserPage({super.key, this.previewPath, this.sessionId});

  /// 从工具结果缩略图进入时的缩略图路径，用来定位产生它的会话。
  final String? previewPath;

  /// 直接打开的会话（话题页交接横幅「去处理」）。
  final String? sessionId;

  @override
  Widget build(BuildContext context) => Theme(
    data: browserTheme(Theme.of(context)),
    child: _BrowserBody(previewPath: previewPath, sessionId: sessionId),
  );
}

class _BrowserBody extends ConsumerStatefulWidget {
  const _BrowserBody({this.previewPath, this.sessionId});

  final String? previewPath;
  final String? sessionId;

  @override
  ConsumerState<_BrowserBody> createState() => _BrowserBodyState();
}

class _BrowserBodyState extends ConsumerState<_BrowserBody>
    with BrowserPageDialogs<_BrowserBody>, BrowserPageCoDrive<_BrowserBody>
    implements BrowserChrome {
  @override
  late final BrowserController browser;
  @override
  final TextEditingController address = TextEditingController();
  @override
  final FocusNode addressFocus = FocusNode();
  @override
  final ValueNotifier<double> progress = ValueNotifier<double>(1);
  @override
  bool isEditing = false;
  @override
  bool isCompact = false;
  @override
  bool isShowingTabs = false;
  bool _exiting = false;
  int _scrollAnchor = 0;

  /// 工具栏收起/展开上次因滚动切换的时间。网页内容高度变化（比如展开
  /// 或收起一项）常带来一次较大的程序性滚动，而这次切换又会让 WebView
  /// 实际尺寸跟着变——不加冷却的话两者会互相触发，来回抖动。
  DateTime? _lastToolbarToggleAt;
  static const _toolbarToggleCooldown = Duration(milliseconds: 350);

  bool get _isWide =>
      MediaQuery.sizeOf(context).width >= kBrowserWideBreakpoint;

  @override
  void initState() {
    super.initState();
    browser = BrowserController(
      manager: ref.read(browserSessionManagerProvider),
      repository: ref.read(userTabRepositoryProvider),
    );
    browser.navigation.onError = (message) {
      if (mounted) AppToast.error(context, message);
    };
    addressFocus.addListener(_onAddressFocus);
    startFollowingAgent();
    unawaited(_restore());
  }

  @override
  void dispose() {
    stopFollowingAgent();
    addressFocus.removeListener(_onAddressFocus);
    browser.dispose();
    address.dispose();
    addressFocus.dispose();
    progress.dispose();
    super.dispose();
  }

  Future<void> _restore() async {
    final released = await browser.restore(
      previewPath: widget.previewPath,
      sessionId: widget.sessionId,
    );
    if (mounted && released) {
      AppToast.info(context, '这一步的浏览器会话已释放，无法查看实时页面');
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: browser.listenable,
      builder: (context, _) {
        final view = browser.tabs.resolve(showTabs: isShowingTabs);
        if (view == null) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        _applyView(view);
        return PopScope(
          canPop: _exiting,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) unawaited(_handleBack());
          },
          child: _isWide
              ? BrowserWideLayout(chrome: this, view: view)
              : BrowserMobileLayout(chrome: this, view: view),
        );
      },
    );
  }

  /// 换了展示的标签/会话：重置工具条，并在帧后同步地址栏与前进后退状态
  /// （构建期间不能改 controller / notifier，会在 build 中触发重建）。
  void _applyView(BrowserView view) {
    if (view.needsReopen) browser.navigation.reopenIfNeeded(view.id);
    if (!view.isFresh) return;
    browser.navigation.resetHistory();
    isCompact = false;
    _scrollAnchor = 0;
    final id = view.id;
    final session = view.session;
    final text = view.isHome ? '' : browser.tabs.urlOf(id) ?? '';
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final tabs = browser.tabs;
      if (!mounted || tabs.currentId != id || tabs.shownSession != session) {
        return;
      }
      if (!isEditing) address.text = text;
      progress.value = 1;
      if (session != null) {
        unawaited(browser.navigation.syncNavigation(session));
      }
    });
  }

  /// 宽屏地址框失焦（点了网页别处）就收起联想；手机搜索页是全屏的，收起
  /// 键盘不等于离开搜索。
  void _onAddressFocus() {
    if (!addressFocus.hasFocus && isEditing && mounted && _isWide) {
      closeSearch();
    }
  }

  Future<void> _handleBack() async {
    if (isShowingTabs) return closeTabSwitcher();
    if (isEditing) return closeSearch();
    final tabs = browser.tabs;
    if (tabs.homeId != null && tabs.homeId == tabs.currentId) {
      return tabs.leaveHome();
    }
    final id = tabs.currentId;
    final s = tabs.shownSession;
    if (id != null && !tabs.isWatching(id) && s != null) {
      if (browser.navigation.canBack) return userAction(id, s.goBack);
    }
    if (mounted) exit();
  }

  // ---------------------------------------------------------------- 契约

  @override
  void openSearch() {
    final tabs = browser.tabs;
    final id = tabs.currentId;
    address.text = id == null || tabs.homeId == id ? '' : tabs.urlOf(id) ?? '';
    address.selection = TextSelection(
      baseOffset: 0,
      extentOffset: address.text.length,
    );
    setState(() => isEditing = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && isEditing) addressFocus.requestFocus();
    });
  }

  @override
  void closeSearch() {
    addressFocus.unfocus();
    if (isEditing) setState(() => isEditing = false);
  }

  @override
  void expandToolbar() => setState(() => isCompact = false);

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
    closeSearch();
    setState(() => isCompact = false);
    browser.tabs.goHome(view.id);
  }

  @override
  void leaveHome() => browser.tabs.leaveHome();

  /// 手机新标签停在首页（首页有大搜索框）；宽屏直接聚焦地址框。
  @override
  void newTab() {
    closeSearch();
    _setShowTabs(false);
    address.clear();
    browser.tabs.newTab();
    if (_isWide) openSearch();
  }

  @override
  void selectTab(String id) {
    closeSearch();
    _setShowTabs(false);
    browser.tabs.select(id);
  }

  @override
  Future<void> closeTab(String id) async {
    final tabs = browser.tabs;
    if (tabs.isWatching(id)) return explainPreview();
    if (id == tabs.draftId) return tabs.discardDraft(id);
    await closeSessions([id]);
  }

  @override
  void openTabs() {
    closeSearch();
    _setShowTabs(true);
    browser.previews.captureAll(browser.tabs.currentId);
  }

  @override
  void closeTabSwitcher() => _setShowTabs(false);

  void _setShowTabs(bool value) {
    browser.previews.isActive = value;
    if (isShowingTabs != value) setState(() => isShowingTabs = value);
  }

  @override
  void showMenu(BrowserView view) =>
      showBrowserMenuSheet(context, chrome: this, view: view);

  @override
  void openLibrary(int tab) {
    showBrowserLibrarySheet(
      context,
      initialTab: tab,
      onOpen: (url) =>
          go(browser.tabs.currentId ?? browser.tabs.newUserTabId(), url),
    );
  }

  @override
  void explainPreview() => AppToast.info(context, '正在旁观，操作网页请先点「接管」');

  @override
  Future<void> userAction(String id, Future<void> Function() action) async {
    if (browser.tabs.isWatching(id)) return explainPreview();
    try {
      await action();
    } catch (_) {
      if (mounted && browser.tabs.currentId == id) {
        AppToast.error(context, '网页操作失败，请重新加载');
      }
    }
  }

  @override
  Future<void> go(String id, String input) =>
      browser.navigation.go(id, input, onAccepted: closeSearch);

  @override
  Future<void> stopLoading(HeadlessBrowserSession session) async {
    await session.stopLoading();
    if (mounted && browser.tabs.shownSession == session) progress.value = 1;
  }

  @override
  void onPageScroll(int y) {
    if (isEditing || isShowingTabs || _isWide) return;
    final delta = y - _scrollAnchor;
    if (y > 0 && delta.abs() < 64) return;
    _scrollAnchor = y;
    final compact = y > 100 && delta > 0;
    if (isCompact == compact) return;
    final now = DateTime.now();
    if (_lastToolbarToggleAt != null &&
        now.difference(_lastToolbarToggleAt!) < _toolbarToggleCooldown) {
      return;
    }
    _lastToolbarToggleAt = now;
    setState(() => isCompact = compact);
  }

  /// 标题显示在顶栏、多窗口卡片和宽屏标签条上，变了就重建。
  @override
  void onPageTitleChanged() {
    if (mounted) setState(() {});
  }

  @override
  void onPageUrlChanged(
    BrowserView view,
    HeadlessBrowserSession session,
    String url,
  ) {
    browser.previews.invalidate(view.id);
    unawaited(browser.navigation.syncNavigation(session));
    if (browser.tabs.homeId != view.id && !isEditing && address.text != url) {
      address.text = url;
    }
    browser.tabs.scheduleSave();
    if (mounted) setState(() {});
  }
}
