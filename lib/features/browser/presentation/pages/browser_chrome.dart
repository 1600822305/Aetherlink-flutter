import 'package:aetherlink_browser/aetherlink_browser.dart';
import 'package:flutter/widgets.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_controller.dart';
import 'package:aetherlink_flutter/features/browser/application/browser_view.dart';

/// 宽于该值用顶部标签条 + 完整工具栏布局，否则用手机底部工具条布局。
const double kBrowserWideBreakpoint = 840;

/// 浏览器页对布局组件暴露的契约。
///
/// 布局（手机 / 宽屏）、视口、菜单、多窗口只负责摆放，所有行为都通过这里回到
/// 页面：需要 `BuildContext` 的弹窗、提示和焦点由页面处理，业务状态在
/// [browser] 的各个控制器里。换一套界面只需要替换布局文件，不碰页面和控制器。
abstract interface class BrowserChrome {
  BrowserController get browser;
  TextEditingController get address;
  FocusNode get addressFocus;

  /// 当前网页加载进度，1 表示加载完成。
  ValueNotifier<double> get progress;

  bool get isEditing;

  /// 手机上网页下滑后工具条收成一行网址。
  bool get isCompact;
  bool get isShowingTabs;

  void expandToolbar();
  void exit();

  void goHome(BrowserView view);
  void leaveHome();
  void newTab();
  void selectTab(String id);
  Future<void> closeTab(String id);
  Future<void> closePersonalTabs(BrowserView view);
  void openTabs();
  void closeTabSwitcher();

  void showMenu(BrowserView view);
  void openLibrary(int tab);
  Future<void> chooseSearchEngine();
  Future<void> clearCache();

  /// 旁观中尝试操作网页时提示先接管。
  void explainPreview();

  /// 执行改变网页的操作；旁观中会被拦下并提示。
  Future<void> userAction(String id, Future<void> Function() action);
  Future<void> go(String id, String input);
  Future<void> tryHttp(String id, Uri target);

  /// 停止加载；仍在展示该会话时把进度条收起。
  Future<void> stopLoading(HeadlessBrowserSession session);

  void onPageScroll(int y);
  void onPageTitleChanged();
  void onPageUrlChanged(
    BrowserView view,
    HeadlessBrowserSession session,
    String url,
  );
}
