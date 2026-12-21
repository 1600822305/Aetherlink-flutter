import 'package:flutter/material.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_view.dart';
import 'package:aetherlink_flutter/features/browser/presentation/bars/browser_bottom_bar.dart';
import 'package:aetherlink_flutter/features/browser/presentation/bars/browser_title_bar.dart';
import 'package:aetherlink_flutter/features/browser/presentation/codrive/codrive_capsule.dart';
import 'package:aetherlink_flutter/features/browser/presentation/pages/browser_chrome.dart';
import 'package:aetherlink_flutter/features/browser/presentation/search/browser_search_page.dart';
import 'package:aetherlink_flutter/features/browser/presentation/tabs/tab_switcher.dart';
import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';
import 'package:aetherlink_flutter/features/browser/presentation/viewport/browser_viewport.dart';

/// 手机布局（小米国内版）：顶栏（标题）+ 网页 + 底栏（‹ › [N] ≡ ⌂）。
/// 起始页不显示顶栏；网页下滑后顶栏收成一行网址、底栏隐藏。搜索页和多窗口
/// 盖在最上层，网页保持挂载。
class BrowserMobileLayout extends StatelessWidget {
  const BrowserMobileLayout({
    super.key,
    required this.chrome,
    required this.view,
  });

  final BrowserChrome chrome;
  final BrowserView view;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    final tabs = chrome.browser.tabs;
    final atStart =
        view.isHome ||
        (view.id == tabs.draftId &&
            !chrome.browser.navigation.hasError(view.id));
    final compact =
        chrome.isCompact &&
        !chrome.isEditing &&
        !chrome.isShowingTabs &&
        view.session != null &&
        !atStart;
    final capsule = atStart
        ? null
        : CoDriveCapsule.maybe(chrome: chrome, view: view);
    return Scaffold(
      backgroundColor: p.card,
      resizeToAvoidBottomInset: true,
      body: Stack(
        children: [
          Column(
            children: [
              AnimatedSize(
                duration: const Duration(milliseconds: 160),
                curve: Curves.easeOut,
                alignment: Alignment.topCenter,
                child: SafeArea(
                  bottom: false,
                  child: atStart
                      ? const SizedBox.shrink()
                      : compact
                      ? CompactUrlStrip(chrome: chrome, view: view)
                      : BrowserTitleBar(chrome: chrome, view: view),
                ),
              ),
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    BrowserViewport(chrome: chrome, view: view),
                    if (capsule != null)
                      Positioned(
                        left: 10,
                        right: 10,
                        bottom: 12,
                        child: AnimatedOpacity(
                          duration: const Duration(milliseconds: 160),
                          curve: Curves.easeOut,
                          opacity: compact ? 0 : 1,
                          child: IgnorePointer(ignoring: compact, child: capsule),
                        ),
                      ),
                  ],
                ),
              ),
              AnimatedSize(
                duration: const Duration(milliseconds: 160),
                curve: Curves.easeOut,
                alignment: Alignment.bottomCenter,
                child: compact
                    ? const SizedBox.shrink()
                    : BrowserBottomBar(chrome: chrome, view: view),
              ),
            ],
          ),
          if (chrome.isEditing && !chrome.isShowingTabs)
            Positioned.fill(
              child: BrowserSearchPage(chrome: chrome, view: view),
            ),
          if (chrome.isShowingTabs)
            Positioned.fill(
              child: TabSwitcher(chrome: chrome, view: view),
            ),
        ],
      ),
    );
  }
}
