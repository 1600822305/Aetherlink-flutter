import 'package:aetherlink_browser/aetherlink_browser.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_view.dart';
import 'package:aetherlink_flutter/features/browser/presentation/bars/bar_icon_button.dart';
import 'package:aetherlink_flutter/features/browser/presentation/bars/wide_address_field.dart';
import 'package:aetherlink_flutter/features/browser/presentation/codrive/codrive_capsule.dart';
import 'package:aetherlink_flutter/features/browser/presentation/pages/browser_chrome.dart';
import 'package:aetherlink_flutter/features/browser/presentation/tabs/wide_tab.dart';
import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';
import 'package:aetherlink_flutter/features/browser/presentation/viewport/browser_viewport.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/browser/browser_library.dart';

/// 宽屏布局（≥ [kBrowserWideBreakpoint]）：顶部标签条 + 工具栏（导航、灰底
/// 地址框、资料库、菜单）。视觉规范与手机一致：灰白配色、线性图标。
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
    final p = BrowserPalette.of(context);
    final capsule = CoDriveCapsule.maybe(
      view: view,
      manager: chrome.browser.manager,
      isFloating: false,
    );
    return Scaffold(
      backgroundColor: p.card,
      body: SafeArea(
        child: Column(
          children: [
            _WideTabStrip(chrome: chrome, view: view),
            _WideToolbar(chrome: chrome, view: view),
            if (capsule != null)
              Container(
                color: p.page,
                padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
                child: capsule,
              ),
            Divider(height: 1, color: p.line),
            Expanded(
              child: BrowserViewport(
                chrome: chrome,
                view: view,
                showInlineSuggestions: true,
              ),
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
    final p = BrowserPalette.of(context);
    final tabs = chrome.browser.tabs;
    return Container(
      height: 42,
      color: p.page,
      child: Row(
        children: [
          BarIconButton(
            tooltip: '退出浏览器',
            icon: LucideIcons.arrowLeft,
            size: 18,
            extent: 42,
            onTap: chrome.exit,
          ),
          Expanded(
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(top: 8),
              children: [
                for (final t in view.tabs)
                  WideTab(
                    title: t.isOpened ? tabs.titleOf(t.id) : '新标签',
                    isAgent: !t.isUserTab,
                    isAgentActive:
                        !t.isUserTab &&
                        t.info?.ownership == SessionOwnership.agent,
                    isSelected: t.id == view.id,
                    onTap: () => chrome.selectTab(t.id),
                    onClose: () => chrome.closeTab(t.id),
                  ),
              ],
            ),
          ),
          BarIconButton(
            tooltip: '新标签',
            icon: LucideIcons.plus,
            size: 18,
            extent: 42,
            onTap: chrome.newTab,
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
    final navigation = chrome.browser.navigation;
    final s = view.session;
    final canDrive = !view.isWatching && s != null;
    final atStart = view.isHome || chrome.browser.tabs.draftId == view.id;
    return SizedBox(
      height: 52,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          children: [
            BarIconButton(
              tooltip: view.isHome ? '返回网页' : '后退',
              icon: LucideIcons.chevronLeft,
              size: 19,
              extent: 38,
              onTap: view.isHome
                  ? chrome.leaveHome
                  : canDrive && navigation.canBack
                  ? () => chrome.userAction(view.id, s.goBack)
                  : null,
            ),
            BarIconButton(
              tooltip: '前进',
              icon: LucideIcons.chevronRight,
              size: 19,
              extent: 38,
              onTap: canDrive && navigation.canForward
                  ? () => chrome.userAction(view.id, s.goForward)
                  : null,
            ),
            ValueListenableBuilder<double>(
              valueListenable: chrome.progress,
              builder: (context, progress, _) {
                final loading = s != null && progress < 1;
                return BarIconButton(
                  tooltip: loading ? '停止加载' : '刷新',
                  icon: loading ? LucideIcons.x : LucideIcons.rotateCw,
                  size: 18,
                  extent: 38,
                  onTap: canDrive
                      ? () => chrome.userAction(
                          view.id,
                          loading ? () => chrome.stopLoading(s) : s.reload,
                        )
                      : null,
                );
              },
            ),
            BarIconButton(
              tooltip: '首页',
              icon: LucideIcons.house,
              size: 18,
              extent: 38,
              onTap: atStart ? null : () => chrome.goHome(view),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 680),
                  child: Row(
                    children: [
                      Expanded(
                        child: WideAddressField(chrome: chrome, view: view),
                      ),
                      _WideBookmarkButton(view: view),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            ListenableBuilder(
              listenable: BrowserLibrary.instance,
              builder: (context, _) {
                final downloading = BrowserLibrary.instance.isDownloading;
                return BarIconButton(
                  tooltip: '书签 / 历史 / 下载',
                  size: 19,
                  extent: 38,
                  onTap: () => chrome.openLibrary(downloading ? 2 : 0),
                  child: Badge(
                    isLabelVisible: downloading,
                    backgroundColor: BrowserPalette.of(context).accent,
                    child: const Icon(LucideIcons.libraryBig),
                  ),
                );
              },
            ),
            BarIconButton(
              tooltip: '菜单',
              icon: LucideIcons.menu,
              size: 19,
              extent: 38,
              onTap: () => chrome.showMenu(view),
            ),
          ],
        ),
      ),
    );
  }
}

class _WideBookmarkButton extends StatelessWidget {
  const _WideBookmarkButton({required this.view});

  final BrowserView view;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    final url = view.session?.lastUrl;
    final target = url != null && url.startsWith('http') ? url : null;
    return ListenableBuilder(
      listenable: BrowserLibrary.instance,
      builder: (context, _) {
        final library = BrowserLibrary.instance;
        final marked = target != null && library.isBookmarked(target);
        return BarIconButton(
          tooltip: marked ? '取消收藏' : '收藏',
          size: 18,
          extent: 38,
          onTap: target == null
              ? null
              : () => library.toggleBookmark(
                  target,
                  view.session?.lastTitle ?? '',
                ),
          child: Icon(LucideIcons.star, color: marked ? p.accent : null),
        );
      },
    );
  }
}
