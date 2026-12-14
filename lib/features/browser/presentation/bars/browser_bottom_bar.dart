import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_view.dart';
import 'package:aetherlink_flutter/features/browser/presentation/bars/bar_icon_button.dart';
import 'package:aetherlink_flutter/features/browser/presentation/bars/tab_count_badge.dart';
import 'package:aetherlink_flutter/features/browser/presentation/pages/browser_chrome.dart';
import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';

/// 手机底栏，按小米国内版顺序：后退、前进、标签数、菜单、首页。
/// 旁观智能体时前进后退置灰（只能看，不能动它的页面）。
class BrowserBottomBar extends StatelessWidget {
  const BrowserBottomBar({super.key, required this.chrome, required this.view});

  final BrowserChrome chrome;
  final BrowserView view;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    final s = view.session;
    final navigation = chrome.browser.navigation;
    final canDrive = !view.isWatching && s != null;
    final atStart = view.isHome || chrome.browser.tabs.draftId == view.id;
    return Material(
      color: p.card,
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: BrowserMetrics.barHeight,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              BarIconButton(
                tooltip: view.isHome ? '返回网页' : '后退',
                icon: LucideIcons.chevronLeft,
                onTap: view.isHome
                    ? chrome.leaveHome
                    : canDrive && navigation.canBack
                    ? () => chrome.userAction(view.id, s.goBack)
                    : null,
              ),
              BarIconButton(
                tooltip: '前进',
                icon: LucideIcons.chevronRight,
                onTap: canDrive && !view.isHome && navigation.canForward
                    ? () => chrome.userAction(view.id, s.goForward)
                    : null,
              ),
              BarIconButton(
                tooltip: '多窗口',
                onTap: chrome.openTabs,
                child: TabCountBadge(
                  count: view.tabs.length,
                  hasActiveAgent: view.hasActiveAgent,
                ),
              ),
              BarIconButton(
                tooltip: '菜单',
                icon: LucideIcons.menu,
                onTap: () => chrome.showMenu(view),
              ),
              BarIconButton(
                tooltip: '首页',
                icon: LucideIcons.house,
                onTap: atStart ? null : () => chrome.goHome(view),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
