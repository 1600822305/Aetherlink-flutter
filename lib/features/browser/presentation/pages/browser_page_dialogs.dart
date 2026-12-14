import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_controller.dart';
import 'package:aetherlink_flutter/features/browser/application/browser_view.dart';
import 'package:aetherlink_flutter/features/browser/presentation/dialogs/browser_confirm_dialog.dart';
import 'package:aetherlink_flutter/features/browser/presentation/dialogs/search_engine_sheet.dart';
import 'package:aetherlink_flutter/shared/widgets/app_toast.dart';

/// 浏览器页里需要确认框 / 提示的操作。从页面拆出来，页面只剩状态与路由；
/// 各方法实现 `BrowserChrome` 里对应的成员。
mixin BrowserPageDialogs<T extends StatefulWidget> on State<T> {
  BrowserController get browser;
  void selectTab(String id);
  Future<void> go(String id, String input);

  Future<void> closePersonalTabs(BrowserView view) async {
    final ids = [
      for (final t in view.tabs)
        if (t.isOpened && t.isUserTab) t.id,
    ];
    if (ids.isEmpty) return;
    final confirmed = await showBrowserConfirmDialog(
      context,
      title: '关闭 ${ids.length} 个我的标签？',
      message: '智能体标签不受影响。关闭后可以点底栏的 ↶ 恢复网址，但网页里填写的内容不会保留。',
      confirmLabel: '关闭',
    );
    if (mounted && confirmed) await closeSessions(ids);
  }

  Future<void> closeSessions(List<String> ids) async {
    final closed = await browser.tabs.closeSessions(ids);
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
          if (!mounted || browser.tabs.lastClosed != closed) return;
          undoClose();
        },
      ),
    );
  }

  void undoClose() {
    final closed = browser.tabs.lastClosed;
    if (closed == null) return;
    final restore = browser.tabs.reopenClosed(closed);
    if (restore != null) selectTab(restore);
  }

  Future<void> chooseSearchEngine() async {
    final search = browser.search;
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

  Future<void> clearCache() async {
    final confirmed = await showBrowserConfirmDialog(
      context,
      title: '清除网页缓存？',
      message: '清除所有浏览器标签共享的网络资源缓存和图标缓存，不删除书签、浏览历史或 Cookie。',
      confirmLabel: '清除',
    );
    if (!mounted || !confirmed) return;
    try {
      await browser.clearCache();
      if (!mounted) return;
      setState(() {});
      AppToast.success(context, '网页缓存已清除');
    } catch (_) {
      if (mounted) AppToast.error(context, '当前平台无法清除网页缓存');
    }
  }

  Future<void> tryHttp(String id, Uri target) async {
    final confirmed = await showBrowserConfirmDialog(
      context,
      title: '使用未加密连接？',
      message: '将使用 HTTP 打开 ${target.host}。传输内容可能被查看或修改，请勿输入密码、银行卡号等敏感信息。',
      confirmLabel: '使用 HTTP',
    );
    if (mounted &&
        confirmed &&
        browser.navigation.acceptsHttpFallback(id, target)) {
      await go(id, target.toString());
    }
  }

  Future<void> share(String url, String title) async {
    try {
      await SharePlus.instance.share(ShareParams(text: url, subject: title));
    } catch (_) {
      if (mounted) AppToast.error(context, '当前平台无法分享');
    }
  }
}
