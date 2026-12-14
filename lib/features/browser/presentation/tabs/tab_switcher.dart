import 'package:aetherlink_browser/aetherlink_browser.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_url_format.dart';
import 'package:aetherlink_flutter/features/browser/application/browser_view.dart';
import 'package:aetherlink_flutter/features/browser/presentation/pages/browser_chrome.dart';
import 'package:aetherlink_flutter/features/browser/presentation/tabs/tab_card.dart';

/// 手机多窗口：全屏卡片网格。用户标签可左右滑动关闭，智能体标签不能。
class TabSwitcher extends StatelessWidget {
  const TabSwitcher({super.key, required this.chrome, required this.view});

  final BrowserChrome chrome;
  final BrowserView view;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: chrome.browser.previews.revision,
      builder: (context, _, _) => _buildGrid(context),
    );
  }

  Widget _buildGrid(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final width = MediaQuery.sizeOf(context).width;
    final tabs = chrome.browser.tabs;
    final previews = chrome.browser.previews;
    return Material(
      color: cs.surfaceContainerLow,
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
              child: Row(
                children: [
                  Text(
                    '${view.tabs.length} 个标签页',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const Spacer(),
                  if (view.hasPersonalTabs)
                    IconButton(
                      tooltip: '关闭所有个人标签',
                      icon: const Icon(LucideIcons.trash2, size: 18),
                      onPressed: () => chrome.closePersonalTabs(view),
                    ),
                  TextButton(
                    onPressed: chrome.closeTabSwitcher,
                    child: const Text('完成'),
                  ),
                ],
              ),
            ),
            Expanded(
              child: GridView.count(
                crossAxisCount: width >= 600 ? 3 : 2,
                childAspectRatio: 0.72,
                mainAxisSpacing: 12,
                crossAxisSpacing: 12,
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                children: [
                  for (final t in view.tabs)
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
                        isAgent: !t.isUserTab,
                        isPaused:
                            !t.isUserTab &&
                            t.info?.ownership != SessionOwnership.agent,
                        isSelected: t.id == view.id,
                        thumbnail: previews.thumbnailOf(t.id),
                        onTap: () => chrome.selectTab(t.id),
                        onClose: () => chrome.closeTab(t.id),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.tonalIcon(
                  onPressed: chrome.newTab,
                  icon: const Icon(LucideIcons.plus, size: 18),
                  label: const Text('新标签'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
