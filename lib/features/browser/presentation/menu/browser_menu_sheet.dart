import 'dart:io';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_url_format.dart';
import 'package:aetherlink_flutter/features/browser/application/browser_view.dart';
import 'package:aetherlink_flutter/features/browser/presentation/dialogs/browser_sheet.dart';
import 'package:aetherlink_flutter/features/browser/presentation/menu/agent_sessions_card.dart';
import 'package:aetherlink_flutter/features/browser/presentation/menu/menu_tile.dart';
import 'package:aetherlink_flutter/features/browser/presentation/pages/browser_chrome.dart';
import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/browser/browser_library.dart';
import 'package:aetherlink_flutter/shared/widgets/app_toast.dart';

/// 菜单（小米式悬浮卡片）：当前站点一行（分享、收藏）、五列功能宫格、
/// 智能体标签卡片。
Future<void> showBrowserMenuSheet(
  BuildContext context, {
  required BrowserChrome chrome,
  required BrowserView view,
}) {
  return showBrowserSheet<void>(
    context,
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
    final s = view.session;
    final url = s?.lastUrl;
    final pageUrl = url != null && url.startsWith('http') ? url : null;
    final watching = view.isWatching;
    final canDrive = !watching && s != null;
    final isMobile = Platform.isAndroid || Platform.isIOS;
    final tiles = <MenuTile>[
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
        icon: LucideIcons.squarePlus,
        label: '新标签',
        onTap: () => act(chrome.newTab),
      ),
      MenuTile(
        icon: LucideIcons.link,
        label: '复制链接',
        onTap: pageUrl == null
            ? null
            : () => act(
                () => AppToast.copy(hostContext, pageUrl, message: '链接已复制'),
              ),
      ),
      MenuTile(
        icon: LucideIcons.arrowRight,
        label: '前进',
        onTap: canDrive && chrome.browser.navigation.canForward
            ? () => act(() => chrome.userAction(view.id, s.goForward))
            : null,
      ),
      if (isMobile)
        MenuTile(
          icon: LucideIcons.monitor,
          label: '桌面版',
          isOn: s?.isDesktopMode == true,
          onTap: canDrive
              ? () => act(() => chrome.userAction(view.id, s.toggleDesktopMode))
              : null,
        ),
      MenuTile(
        icon: LucideIcons.search,
        label: '搜索引擎',
        onTap: () => act(chrome.chooseSearchEngine),
      ),
      MenuTile(
        icon: LucideIcons.eraser,
        label: '清除缓存',
        onTap: () => act(chrome.clearCache),
      ),
      MenuTile(
        icon: LucideIcons.x,
        label: '关闭标签',
        onTap: watching ? null : () => act(() => chrome.closeTab(view.id)),
      ),
      MenuTile(
        icon: LucideIcons.logOut,
        label: '退出',
        onTap: () => act(chrome.exit),
      ),
    ];
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 6, 14, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _MenuHeader(
            chrome: chrome,
            view: view,
            pageUrl: pageUrl,
            onShare: pageUrl == null
                ? null
                : () =>
                      act(() => chrome.share(pageUrl, s?.lastTitle ?? pageUrl)),
          ),
          GridView.count(
            crossAxisCount: 5,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            padding: const EdgeInsets.symmetric(vertical: 10),
            mainAxisSpacing: 6,
            childAspectRatio: 0.95,
            children: tiles,
          ),
          AgentSessionsCard(chrome: chrome, view: view, act: act),
        ],
      ),
    );
  }
}

class _MenuHeader extends StatelessWidget {
  const _MenuHeader({
    required this.chrome,
    required this.view,
    required this.pageUrl,
    required this.onShare,
  });

  final BrowserChrome chrome;
  final BrowserView view;
  final String? pageUrl;
  final VoidCallback? onShare;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    final tabs = chrome.browser.tabs;
    final host = browserHostOf(pageUrl);
    final subtitle = view.isHome
        ? '内置浏览器'
        : view.isWatching
        ? '旁观中 · 操作网页需先接管'
        : !view.isUserTab
        ? '智能体的标签 · ${host.isEmpty ? '内置浏览器' : host}'
        : host.isEmpty
        ? '内置浏览器'
        : host;
    return Container(
      padding: const EdgeInsets.fromLTRB(4, 0, 0, 10),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: p.line)),
      ),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(color: p.fill, shape: BoxShape.circle),
            child: Icon(
              view.isUserTab ? LucideIcons.orbit : LucideIcons.bot,
              size: 20,
              color: view.isUserTab ? p.accent : p.agent,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  view.isHome ? '首页' : tabs.titleOf(view.id),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: p.text,
                  ),
                ),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: p.textMuted),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: '分享',
            iconSize: 19,
            color: p.textSecondary,
            icon: const Icon(LucideIcons.share2),
            onPressed: onShare,
          ),
          ListenableBuilder(
            listenable: BrowserLibrary.instance,
            builder: (context, _) {
              final library = BrowserLibrary.instance;
              final url = pageUrl;
              final marked = url != null && library.isBookmarked(url);
              return IconButton(
                tooltip: marked ? '取消收藏' : '收藏',
                iconSize: 19,
                color: marked ? p.accent : p.textSecondary,
                icon: const Icon(LucideIcons.star),
                onPressed: url == null
                    ? null
                    : () => library.toggleBookmark(
                        url,
                        view.session?.lastTitle ?? '',
                      ),
              );
            },
          ),
        ],
      ),
    );
  }
}
