import 'package:aetherlink_browser/aetherlink_browser.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_url_format.dart';
import 'package:aetherlink_flutter/features/browser/application/browser_view.dart';
import 'package:aetherlink_flutter/features/browser/presentation/pages/browser_chrome.dart';
import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';

/// 菜单里的「智能体标签」卡片（小米这里放扩展程序列表）：每个智能体标签
/// 一行，显示控制状态，右侧一键「接管 / 交回」，点行切过去旁观。
class AgentSessionsCard extends StatelessWidget {
  const AgentSessionsCard({
    super.key,
    required this.chrome,
    required this.view,
    required this.act,
  });

  final BrowserChrome chrome;
  final BrowserView view;
  final void Function(VoidCallback action) act;

  @override
  Widget build(BuildContext context) {
    final agentTabs = view.agentTabs;
    if (agentTabs.isEmpty) return const SizedBox.shrink();
    final p = BrowserPalette.of(context);
    final manager = chrome.browser.manager;
    final tabs = chrome.browser.tabs;
    return Container(
      margin: const EdgeInsets.only(top: 4),
      padding: const EdgeInsets.fromLTRB(12, 4, 6, 4),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? p.fill
            : p.page,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(0, 8, 0, 2),
            child: Row(
              children: [
                Icon(LucideIcons.bot, size: 13, color: p.agent),
                const SizedBox(width: 5),
                Text(
                  '智能体标签 · ${agentTabs.length}',
                  style: TextStyle(fontSize: 12, color: p.textMuted),
                ),
              ],
            ),
          ),
          for (final t in agentTabs)
            _AgentRow(
              title: tabs.titleOf(t.id),
              host: browserHostOf(tabs.urlOf(t.id)),
              ownership: t.info!.ownership,
              onOpen: () => act(() => chrome.selectTab(t.id)),
              onToggle: () => act(
                () => t.info!.ownership == SessionOwnership.agent
                    ? manager.userClaim(t.id)
                    : manager.takeOver(t.id),
              ),
            ),
        ],
      ),
    );
  }
}

class _AgentRow extends StatelessWidget {
  const _AgentRow({
    required this.title,
    required this.host,
    required this.ownership,
    required this.onOpen,
    required this.onToggle,
  });

  final String title;
  final String host;
  final SessionOwnership ownership;
  final VoidCallback onOpen;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    final active = ownership == SessionOwnership.agent;
    final status = switch (ownership) {
      SessionOwnership.agent => '操作中',
      SessionOwnership.delegatedToUser => '已交给你处理',
      SessionOwnership.user => '你已接管',
    };
    final letter = host.isEmpty ? '?' : host.characters.first.toUpperCase();
    return InkWell(
      onTap: onOpen,
      borderRadius: BorderRadius.circular(10),
      child: SizedBox(
        height: 50,
        child: Row(
          children: [
            Container(
              width: 28,
              height: 28,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: p.card,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                letter,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: p.text,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, color: p.text),
                  ),
                  Text(
                    status,
                    style: TextStyle(
                      fontSize: 11,
                      color: p.agent,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
            Material(
              color: active ? p.card : p.accent,
              shape: const StadiumBorder(),
              child: InkWell(
                customBorder: const StadiumBorder(),
                onTap: onToggle,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 13,
                    vertical: 6,
                  ),
                  child: Text(
                    active ? '接管' : '交回',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: active ? p.text : Colors.white,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
