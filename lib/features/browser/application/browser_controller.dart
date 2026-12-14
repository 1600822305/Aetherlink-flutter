import 'package:aetherlink_browser/aetherlink_browser.dart';
import 'package:flutter/foundation.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_address_controller.dart';
import 'package:aetherlink_flutter/features/browser/application/browser_home_preferences.dart';
import 'package:aetherlink_flutter/features/browser/application/browser_navigation_controller.dart';
import 'package:aetherlink_flutter/features/browser/application/browser_preview_controller.dart';
import 'package:aetherlink_flutter/features/browser/application/browser_tabs_controller.dart';
import 'package:aetherlink_flutter/features/browser/domain/repositories/user_tab_repository.dart';

/// 浏览器页的应用层入口：组装标签、导航、缩略图三个控制器，并处理跨控制器
/// 的协作（关闭标签时清理其余两方的状态）。生命周期与浏览器页一致。
class BrowserController {
  factory BrowserController({
    required BrowserSessionManager manager,
    required UserTabRepository repository,
  }) {
    final search = BrowserAddressController();
    final tabs = BrowserTabsController(
      manager: manager,
      repository: repository,
    );
    final navigation = BrowserNavigationController(tabs: tabs, search: search);
    final previews = BrowserPreviewController(tabs: tabs);
    tabs.onForget = (id) {
      navigation.forget(id);
      previews.forget(id);
    };
    return BrowserController._(
      search,
      tabs,
      navigation,
      previews,
      BrowserHomePreferences(),
    );
  }

  BrowserController._(
    this.search,
    this.tabs,
    this.navigation,
    this.previews,
    this.home,
  ) : listenable = Listenable.merge([tabs.manager, tabs, navigation, home]);

  final BrowserAddressController search;
  final BrowserTabsController tabs;
  final BrowserNavigationController navigation;
  final BrowserPreviewController previews;
  final BrowserHomePreferences home;

  /// 页面重建的信号源：会话增减/所有权变化、标签状态、导航状态、首页模块。
  final Listenable listenable;

  BrowserSessionManager get manager => tabs.manager;

  /// 见 [BrowserTabsController.restore]。
  Future<bool> restore({String? previewPath, String? sessionId}) async {
    try {
      await Future.wait([search.load(), home.load()]);
    } catch (_) {
      // 偏好读取失败仍可使用默认搜索。
    }
    return tabs.restore(previewPath: previewPath, sessionId: sessionId);
  }

  /// 清除所有标签共享的网络资源缓存和图标缓存（不删书签、历史、Cookie）。
  /// 当前平台不支持时抛出。
  Future<void> clearCache() async {
    await HeadlessBrowserSession.clearCache();
    previews.clear();
  }

  void dispose() {
    navigation.dispose();
    previews.dispose();
    home.dispose();
    tabs.dispose();
  }
}
