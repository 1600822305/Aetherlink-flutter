import 'dart:io';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_url_format.dart';
import 'package:aetherlink_flutter/features/browser/application/browser_view.dart';
import 'package:aetherlink_flutter/features/browser/presentation/menu/menu_tile.dart';
import 'package:aetherlink_flutter/features/browser/presentation/pages/browser_chrome.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/browser/browser_library.dart';
import 'package:aetherlink_flutter/shared/widgets/app_toast.dart';

/// "更多"菜单：当前页信息、功能宫格、共驾控制权、浏览器设置。
Future<void> showBrowserMenuSheet(
  BuildContext context, {
  required BrowserChrome chrome,
  required BrowserView view,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (sheet) => _BrowserMenu(
      chrome: chrome,
      view: view,
      hostContext: context,
      act: (action) {
        Navigator.pop(sheet);
        action();
      },
    ),
  );
}

class _BrowserMenu extends StatelessWidget {
  const _BrowserMenu({
    required this.chrome,
    required this.view,
    required this.hostContext,
    required this.act,
  });

  final BrowserChrome chrome;
  final BrowserView view;

  /// 浏览器页的 context：面板关闭后弹提示要用它，面板自己的已经失效。
  final BuildContext hostContext;

  /// 先关面板再执行，避免面板盖住后续的弹窗或提示。
  final void Function(VoidCallback action) act;

  @override
  Widget build(BuildContext context) {
    final browser = chrome.browser;
    final tabs = browser.tabs;
    final s = view.session;
    final url = s?.lastUrl;
    final bookmarkUrl = url != null && url.startsWith('http') ? url : null;
    final marked =
        bookmarkUrl != null &&
        BrowserLibrary.instance.isBookmarked(bookmarkUrl);
    final watching = view.isWatching;
    final host = browserHostOf(url);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ListTile(
              leading: const Icon(LucideIcons.globe),
              title: Text(
                view.isHome ? '首页' : tabs.titleOf(view.id),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                view.isHome
                    ? '内置浏览器'
                    : watching
                    ? '旁观中 · 网页操作需先接管'
                    : host.isEmpty
                    ? '内置浏览器'
                    : host,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            Wrap(
              runSpacing: 4,
              children: [
                MenuTile(
                  icon: LucideIcons.arrowRight,
                  label: '前进',
                  onTap: watching || s == null || !browser.navigation.canForward
                      ? null
                      : () =>
                            act(() => chrome.userAction(view.id, s.goForward)),
                ),
                MenuTile(
                  icon: LucideIcons.rotateCw,
                  label: '刷新',
                  onTap: watching || s == null
                      ? null
                      : () => act(() => chrome.userAction(view.id, s.reload)),
                ),
                MenuTile(
                  icon: LucideIcons.star,
                  label: marked ? '取消收藏' : '收藏',
                  highlighted: marked,
                  onTap: bookmarkUrl == null
                      ? null
                      : () => act(
                          () => BrowserLibrary.instance.toggleBookmark(
                            bookmarkUrl,
                            s?.lastTitle ?? '',
                          ),
                        ),
                ),
                MenuTile(
                  icon: LucideIcons.squarePlus,
                  label: '新标签',
                  onTap: () => act(chrome.newTab),
                ),
                MenuTile(
                  icon: LucideIcons.bookMarked,
                  label: '书签',
                  onTap: () => act(() => chrome.openLibrary(0)),
                ),
                MenuTile(
                  icon: LucideIcons.history,
                  label: '历史',
                  onTap: () => act(() => chrome.openLibrary(1)),
                ),
                MenuTile(
                  icon: LucideIcons.download,
                  label: '下载',
                  onTap: () => act(() => chrome.openLibrary(2)),
                ),
                MenuTile(
                  icon: LucideIcons.link,
                  label: '复制链接',
                  onTap: url == null || url.isEmpty
                      ? null
                      : () => act(
                          () =>
                              AppToast.copy(hostContext, url, message: '链接已复制'),
                        ),
                ),
              ],
            ),
            const Divider(),
            if (view.info != null && !view.isUserTab && !view.isHome)
              ListTile(
                leading: Icon(watching ? LucideIcons.hand : LucideIcons.bot),
                title: Text(watching ? '接管' : '交回给智能体'),
                onTap: () => act(
                  () => watching
                      ? browser.manager.userClaim(view.id)
                      : browser.manager.takeOver(view.id),
                ),
              ),
            if (Platform.isAndroid || Platform.isIOS)
              ListTile(
                leading: const Icon(LucideIcons.monitor),
                title: const Text('请求桌面网站'),
                trailing: s?.isDesktopMode == true
                    ? const Icon(LucideIcons.check)
                    : null,
                enabled: s != null && !watching,
                onTap: s == null || watching
                    ? null
                    : () => act(
                        () => chrome.userAction(view.id, s.toggleDesktopMode),
                      ),
              ),
            ListTile(
              leading: const Icon(LucideIcons.search),
              title: const Text('默认搜索引擎'),
              trailing: Text(browser.search.engine.label),
              onTap: () => act(chrome.chooseSearchEngine),
            ),
            ListTile(
              leading: const Icon(LucideIcons.trash2),
              title: const Text('清除网页缓存'),
              onTap: () => act(chrome.clearCache),
            ),
            const Divider(),
            Row(
              children: [
                Expanded(
                  child: TextButton.icon(
                    icon: const Icon(LucideIcons.x, size: 18),
                    label: const Text('关闭标签'),
                    onPressed: watching
                        ? null
                        : () => act(() => chrome.closeTab(view.id)),
                  ),
                ),
                Expanded(
                  child: TextButton.icon(
                    icon: const Icon(LucideIcons.logOut, size: 18),
                    label: const Text('退出浏览器'),
                    onPressed: () => act(chrome.exit),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
