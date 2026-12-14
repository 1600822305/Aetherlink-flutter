import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_url_format.dart';
import 'package:aetherlink_flutter/features/browser/application/browser_view.dart';
import 'package:aetherlink_flutter/features/browser/presentation/bars/address_pill.dart';
import 'package:aetherlink_flutter/features/browser/presentation/bars/dock_button.dart';
import 'package:aetherlink_flutter/features/browser/presentation/bars/glass_surface.dart';
import 'package:aetherlink_flutter/features/browser/presentation/bars/tab_count_badge.dart';
import 'package:aetherlink_flutter/features/browser/presentation/codrive/codrive_status_chip.dart';
import 'package:aetherlink_flutter/features/browser/presentation/pages/browser_chrome.dart';
import 'package:aetherlink_flutter/features/browser/presentation/tabs/tab_switcher.dart';
import 'package:aetherlink_flutter/features/browser/presentation/viewport/browser_viewport.dart';

/// 手机布局：网页 + 可收起的底部工具条（后退 · 首页 · 地址胶囊 · 标签数 · 更多），
/// 标签页用全屏卡片网格切换。
class BrowserMobileLayout extends StatelessWidget {
  const BrowserMobileLayout({
    super.key,
    required this.chrome,
    required this.view,
  });

  static const double _kDockHeight = 56;

  final BrowserChrome chrome;
  final BrowserView view;

  @override
  Widget build(BuildContext context) {
    final s = view.session;
    final showTabs = chrome.isShowingTabs;
    final bottomSafe = MediaQuery.paddingOf(context).bottom;
    final compact =
        chrome.isCompact && !chrome.isEditing && !showTabs && s != null;
    final reserve = (compact ? 36 : _kDockHeight + 8) + bottomSafe;
    final status = CoDriveStatusChip.maybe(
      view: view,
      manager: chrome.browser.manager,
    );
    return Scaffold(
      resizeToAvoidBottomInset: true,
      body: Stack(
        children: [
          Positioned.fill(
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: EdgeInsets.only(bottom: reserve),
                child: Column(
                  children: [
                    Expanded(
                      child: BrowserViewport(chrome: chrome, view: view),
                    ),
                    if (status != null && !showTabs)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: status,
                      ),
                  ],
                ),
              ),
            ),
          ),
          if (compact)
            Positioned(
              left: 12,
              right: 12,
              bottom: bottomSafe,
              child: _CompactUrlStrip(chrome: chrome, view: view),
            ),
          if (!showTabs && !compact)
            Positioned(
              left: 10,
              right: 10,
              bottom: 4 + bottomSafe,
              child: TweenAnimationBuilder<double>(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                tween: Tween(begin: 0, end: 1),
                builder: (_, value, child) => Transform.translate(
                  offset: Offset(0, 12 * (1 - value)),
                  child: child,
                ),
                child: BrowserGlassSurface(
                  radius: _kDockHeight / 2,
                  child: SizedBox(
                    height: _kDockHeight,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: Row(children: _dockChildren()),
                    ),
                  ),
                ),
              ),
            ),
          if (showTabs)
            Positioned.fill(
              child: TabSwitcher(chrome: chrome, view: view),
            ),
        ],
      ),
    );
  }

  List<Widget> _dockChildren() {
    final address = Expanded(
      key: const ValueKey('address'),
      child: BrowserAddressPill(chrome: chrome, view: view, height: 42),
    );
    if (chrome.isEditing) {
      return [
        address,
        TextButton(
          onPressed: chrome.addressFocus.unfocus,
          child: const Text('取消'),
        ),
      ];
    }
    final s = view.session;
    final canBack = chrome.browser.navigation.canBack;
    return [
      DockButton(
        tooltip: view.isHome
            ? '返回网页'
            : view.isWatching
            ? '退出旁观'
            : '后退',
        icon: LucideIcons.chevronLeft,
        onTap: view.isHome
            ? chrome.leaveHome
            : view.isWatching
            ? chrome.exit
            : s == null || !canBack
            ? null
            : () => chrome.userAction(view.id, s.goBack),
      ),
      DockButton(
        tooltip: '首页',
        icon: LucideIcons.house,
        onTap: view.isHome || chrome.browser.tabs.draftId == view.id
            ? null
            : () => chrome.goHome(view),
      ),
      const SizedBox(width: 2),
      address,
      const SizedBox(width: 2),
      DockButton(
        tooltip: '标签页',
        onTap: chrome.openTabs,
        child: TabCountBadge(count: view.tabs.length),
      ),
      DockButton(
        tooltip: '更多',
        icon: LucideIcons.ellipsis,
        onTap: () => chrome.showMenu(view),
      ),
    ];
  }
}

/// 网页下滑后的收起态：只剩首页按钮和一行网址，点网址展开工具条。
class _CompactUrlStrip extends StatelessWidget {
  const _CompactUrlStrip({required this.chrome, required this.view});

  final BrowserChrome chrome;
  final BrowserView view;

  @override
  Widget build(BuildContext context) {
    final url = chrome.browser.tabs.urlOf(view.id);
    final insecure = Uri.tryParse(url ?? '')?.scheme == 'http';
    return TweenAnimationBuilder<double>(
      duration: const Duration(milliseconds: 170),
      tween: Tween(begin: 0, end: 1),
      builder: (_, value, child) => Opacity(opacity: value, child: child),
      child: Row(
        children: [
          IconButton(
            tooltip: '首页',
            icon: const Icon(LucideIcons.house, size: 18),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 44, height: 36),
            onPressed: () => chrome.goHome(view),
          ),
          Expanded(
            child: InkWell(
              onTap: chrome.expandToolbar,
              child: SizedBox(
                height: 36,
                child: Center(
                  child: Text(
                    '${insecure ? '不安全 · ' : ''}${browserHostOf(url)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 44),
        ],
      ),
    );
  }
}
