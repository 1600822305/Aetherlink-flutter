import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_view.dart';
import 'package:aetherlink_flutter/features/browser/presentation/bars/address_pill.dart';
import 'package:aetherlink_flutter/features/browser/presentation/codrive/codrive_status_chip.dart';
import 'package:aetherlink_flutter/features/browser/presentation/pages/browser_chrome.dart';
import 'package:aetherlink_flutter/features/browser/presentation/tabs/wide_tab.dart';
import 'package:aetherlink_flutter/features/browser/presentation/viewport/browser_viewport.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/browser/browser_library.dart';

/// 宽屏布局（≥ [kBrowserWideBreakpoint]）：顶部标签条 + 导航/地址/操作工具栏。
class BrowserWideLayout extends StatelessWidget {
  const BrowserWideLayout({
    super.key,
    required this.chrome,
    required this.view,
  });

  final BrowserChrome chrome;
  final BrowserView view;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final status = CoDriveStatusChip.maybe(
      view: view,
      manager: chrome.browser.manager,
    );
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            _WideTabStrip(chrome: chrome, view: view),
            _WideToolbar(chrome: chrome, view: view),
            if (status != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
                child: status,
              ),
            Divider(height: 1, color: cs.outlineVariant),
            Expanded(
              child: BrowserViewport(chrome: chrome, view: view),
            ),
          ],
        ),
      ),
    );
  }
}

class _WideTabStrip extends StatelessWidget {
  const _WideTabStrip({required this.chrome, required this.view});

  final BrowserChrome chrome;
  final BrowserView view;

  @override
  Widget build(BuildContext context) {
    final tabs = chrome.browser.tabs;
    return Container(
      height: 42,
      color: Theme.of(context).colorScheme.surfaceContainer,
      child: Row(
        children: [
          IconButton(
            tooltip: '退出浏览器',
            iconSize: 18,
            icon: const Icon(LucideIcons.arrowLeft),
            onPressed: chrome.exit,
          ),
          Expanded(
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(top: 6),
              children: [
                for (final t in view.tabs)
                  WideTab(
                    title: t.isOpened ? tabs.titleOf(t.id) : '新标签',
                    isAgent: !t.isUserTab,
                    isSelected: t.id == view.id,
                    onTap: () => chrome.selectTab(t.id),
                    onClose: () => chrome.closeTab(t.id),
                  ),
              ],
            ),
          ),
          IconButton(
            tooltip: '新标签',
            iconSize: 18,
            icon: const Icon(LucideIcons.plus),
            onPressed: chrome.newTab,
          ),
        ],
      ),
    );
  }
}

class _WideToolbar extends StatelessWidget {
  const _WideToolbar({required this.chrome, required this.view});

  final BrowserChrome chrome;
  final BrowserView view;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final navigation = chrome.browser.navigation;
    final s = view.session;
    final url = s?.lastUrl;
    final bookmarkUrl = url != null && url.startsWith('http') ? url : null;
    return Container(
      height: 48,
      color: cs.surface,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Row(
        children: [
          IconButton(
            tooltip: '后退',
            iconSize: 18,
            icon: const Icon(LucideIcons.arrowLeft),
            onPressed: view.isHome
                ? chrome.leaveHome
                : view.isWatching || s == null || !navigation.canBack
                ? null
                : () => chrome.userAction(view.id, s.goBack),
          ),
          IconButton(
            tooltip: '前进',
            iconSize: 18,
            icon: const Icon(LucideIcons.arrowRight),
            onPressed: view.isWatching || s == null || !navigation.canForward
                ? null
                : () => chrome.userAction(view.id, s.goForward),
          ),
          IconButton(
            tooltip: '首页',
            icon: const Icon(LucideIcons.house, size: 18),
            onPressed: view.isHome || chrome.browser.tabs.draftId == view.id
                ? null
                : () => chrome.goHome(view),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: BrowserAddressPill(
                  chrome: chrome,
                  view: view,
                  height: 34,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          ListenableBuilder(
            listenable: BrowserLibrary.instance,
            builder: (context, _) {
              final library = BrowserLibrary.instance;
              final marked =
                  bookmarkUrl != null && library.isBookmarked(bookmarkUrl);
              final downloading = library.isDownloading;
              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: marked ? '取消收藏' : '收藏',
                    iconSize: 18,
                    icon: Icon(
                      LucideIcons.star,
                      color: marked ? cs.primary : cs.onSurfaceVariant,
                    ),
                    onPressed: bookmarkUrl == null
                        ? null
                        : () => library.toggleBookmark(
                            bookmarkUrl,
                            s?.lastTitle ?? '',
                          ),
                  ),
                  IconButton(
                    tooltip: '书签 / 历史 / 下载',
                    iconSize: 18,
                    icon: Badge(
                      isLabelVisible: downloading,
                      child: const Icon(LucideIcons.libraryBig),
                    ),
                    onPressed: () => chrome.openLibrary(downloading ? 2 : 0),
                  ),
                ],
              );
            },
          ),
          IconButton(
            tooltip: '更多',
            iconSize: 18,
            icon: const Icon(LucideIcons.ellipsisVertical),
            onPressed: () => chrome.showMenu(view),
          ),
        ],
      ),
    );
  }
}
