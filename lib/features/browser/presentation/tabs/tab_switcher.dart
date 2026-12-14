import 'package:flutter/material.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_url_format.dart';
import 'package:aetherlink_flutter/features/browser/application/browser_view.dart';
import 'package:aetherlink_flutter/features/browser/presentation/pages/browser_chrome.dart';
import 'package:aetherlink_flutter/features/browser/presentation/tabs/tab_card.dart';
import 'package:aetherlink_flutter/features/browser/presentation/tabs/tab_group_segment.dart';
import 'package:aetherlink_flutter/features/browser/presentation/tabs/tab_switcher_bar.dart';
import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';

/// 手机多窗口：浅灰底，「我的 / 智能体」两组，两列卡片网格。
/// 我的标签可左右滑动关闭；智能体标签不能。
class TabSwitcher extends StatefulWidget {
  const TabSwitcher({super.key, required this.chrome, required this.view});

  final BrowserChrome chrome;
  final BrowserView view;

  @override
  State<TabSwitcher> createState() => _TabSwitcherState();
}

class _TabSwitcherState extends State<TabSwitcher> {
  /// 打开时停在当前标签所在的组。
  late bool _showAgent = !widget.view.isUserTab;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    final chrome = widget.chrome;
    final view = widget.view;
    final tabs = chrome.browser.tabs;
    return Material(
      color: p.tabsBackground,
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 12),
              child: Row(
                children: [
                  const SizedBox(width: 64),
                  Expanded(
                    child: Center(
                      child: TabGroupSegment(
                        showAgent: _showAgent,
                        mineCount: view.userTabs.length,
                        hasActiveAgent: view.hasActiveAgent,
                        onChanged: (v) => setState(() => _showAgent = v),
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 64,
                    child: TextButton(
                      style: TextButton.styleFrom(foregroundColor: p.accent),
                      onPressed: chrome.closeTabSwitcher,
                      child: const Text('完成'),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ValueListenableBuilder<int>(
                valueListenable: chrome.browser.previews.revision,
                builder: (context, _, _) => _grid(context),
              ),
            ),
            TabSwitcherBar(
              onCloseAll: view.hasPersonalTabs
                  ? () => chrome.closePersonalTabs(view)
                  : null,
              onNewTab: chrome.newTab,
              onUndo: tabs.lastClosed == null ? null : chrome.undoClose,
            ),
          ],
        ),
      ),
    );
  }

  Widget _grid(BuildContext context) {
    final p = BrowserPalette.of(context);
    final chrome = widget.chrome;
    final view = widget.view;
    final tabs = chrome.browser.tabs;
    final items = _showAgent ? view.agentTabs : view.userTabs;
    if (items.isEmpty) {
      return Center(
        child: Text(
          _showAgent ? '智能体还没有打开网页' : '没有打开的标签',
          style: TextStyle(fontSize: 13, color: p.textMuted),
        ),
      );
    }
    final width = MediaQuery.sizeOf(context).width;
    return GridView.count(
      crossAxisCount: width >= 600 ? 3 : 2,
      childAspectRatio: 0.74,
      mainAxisSpacing: 12,
      crossAxisSpacing: 12,
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      children: [
        for (final t in items)
          Dismissible(
            key: ValueKey(t.id),
            direction: t.isUserTab
                ? DismissDirection.horizontal
                : DismissDirection.none,
            confirmDismiss: (_) async {
              await chrome.closeTab(t.id);
              return false;
            },
            child: TabCard(
              title: t.isOpened ? tabs.titleOf(t.id) : '新标签',
              host: browserHostOf(tabs.urlOf(t.id)),
              ownership: t.isUserTab ? null : t.info?.ownership,
              isSelected: t.id == view.id,
              thumbnail: chrome.browser.previews.thumbnailOf(t.id),
              onTap: () => chrome.selectTab(t.id),
              onClose: () => chrome.closeTab(t.id),
            ),
          ),
      ],
    );
  }
}
