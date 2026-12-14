import 'package:flutter/material.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_view.dart';
import 'package:aetherlink_flutter/features/browser/presentation/home/home_feed_section.dart';
import 'package:aetherlink_flutter/features/browser/presentation/home/home_search_box.dart';
import 'package:aetherlink_flutter/features/browser/presentation/home/page_layout_button.dart';
import 'package:aetherlink_flutter/features/browser/presentation/home/quick_links_grid.dart';
import 'package:aetherlink_flutter/features/browser/presentation/pages/browser_chrome.dart';
import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/browser/browser_library.dart';

/// 新标签起始页（小米 Explore 首页布局）：文字标、描边搜索框、快捷网址、
/// 最近访问；右上角「页面布局」开关控制后两块。
class BrowserStartPage extends StatelessWidget {
  const BrowserStartPage({super.key, required this.chrome, required this.view});

  final BrowserChrome chrome;
  final BrowserView view;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    final home = chrome.browser.home;
    return ColoredBox(
      color: p.card,
      child: ListenableBuilder(
        listenable: Listenable.merge([BrowserLibrary.instance, home]),
        builder: (context, _) => Stack(
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(18, 0, 18, 24),
                  children: [
                    const SizedBox(height: 66),
                    const _Wordmark(),
                    const SizedBox(height: 22),
                    HomeSearchBox(
                      engine: chrome.browser.search.engine.label,
                      onSearch: chrome.openSearch,
                      onChooseEngine: chrome.chooseSearchEngine,
                      onPaste: (text) => chrome.go(view.id, text),
                    ),
                    if (home.showQuickLinks)
                      QuickLinksGrid(onOpen: (url) => chrome.go(view.id, url))
                    else
                      const SizedBox(height: 24),
                    if (home.showRecent)
                      HomeFeedSection(chrome: chrome, view: view),
                  ],
                ),
              ),
            ),
            Positioned(
              top: 4,
              right: 4,
              child: PageLayoutButton(preferences: home),
            ),
          ],
        ),
      ),
    );
  }
}

class _Wordmark extends StatelessWidget {
  const _Wordmark();

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    const style = TextStyle(
      fontSize: 34,
      height: 1,
      fontWeight: FontWeight.w800,
      letterSpacing: -0.6,
    );
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: 'Aether',
            style: style.copyWith(color: p.text),
          ),
          TextSpan(
            text: 'Link',
            style: style.copyWith(color: p.accent),
          ),
        ],
      ),
      textAlign: TextAlign.center,
    );
  }
}
