import 'package:aetherlink_browser/aetherlink_browser.dart';
import 'package:flutter/material.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_view.dart';
import 'package:aetherlink_flutter/features/browser/presentation/library/history_tile.dart';
import 'package:aetherlink_flutter/features/browser/presentation/pages/browser_chrome.dart';
import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/browser/browser_library.dart';

/// 首页「最近访问」：右上角「全部 / 智能体」切换（照搬小米热榜的「全网 /
/// 微博」）。全部 = 智能体正在看的页面置顶（橙色）+ 最近 8 条历史；
/// 智能体 = 只列智能体标签及其状态。
class HomeFeedSection extends StatefulWidget {
  const HomeFeedSection({super.key, required this.chrome, required this.view});

  final BrowserChrome chrome;
  final BrowserView view;

  @override
  State<HomeFeedSection> createState() => _HomeFeedSectionState();
}

class _HomeFeedSectionState extends State<HomeFeedSection> {
  bool _agentOnly = false;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    final chrome = widget.chrome;
    final tabs = chrome.browser.tabs;
    final agentTabs = widget.view.agentTabs;
    final history = _agentOnly
        ? const <BrowserHistoryEntry>[]
        : BrowserLibrary.instance.history.take(8).toList();
    final rows = <Widget>[
      for (final t in agentTabs)
        _FeedRow(
          rank: null,
          title: tabs.titleOf(t.id),
          tag: _statusOf(t.info!.ownership),
          isAgent: true,
          onTap: () => chrome.selectTab(t.id),
        ),
      for (final (i, h) in history.indexed)
        _FeedRow(
          rank: agentTabs.length + i + 1,
          title: h.title.isEmpty ? h.url : h.title,
          tag: browserTimeLabel(h.visitedAt),
          onTap: () => chrome.go(widget.view.id, h.url),
          onLongPress: () => BrowserLibrary.instance.removeHistory(h.url),
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(2, 0, 2, 4),
          child: Row(
            children: [
              Text(
                '最近访问',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: p.text,
                ),
              ),
              const Spacer(),
              _SegmentText('全部', !_agentOnly, () {
                setState(() => _agentOnly = false);
              }),
              const SizedBox(width: 12),
              _SegmentText('智能体', _agentOnly, () {
                setState(() => _agentOnly = true);
              }),
            ],
          ),
        ),
        if (rows.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 18),
            child: Text(
              _agentOnly ? '智能体还没有打开网页' : '还没有浏览记录',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: p.textMuted),
            ),
          )
        else
          ...rows,
      ],
    );
  }

  static String _statusOf(SessionOwnership ownership) => switch (ownership) {
    SessionOwnership.agent => '智能体浏览中',
    SessionOwnership.delegatedToUser => '等你处理',
    SessionOwnership.user => '你已接管',
  };
}

class _SegmentText extends StatelessWidget {
  const _SegmentText(this.label, this.isSelected, this.onTap);

  final String label;
  final bool isSelected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    return GestureDetector(
      onTap: onTap,
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          color: isSelected ? p.text : p.textMuted,
          fontWeight: isSelected ? FontWeight.w700 : FontWeight.w400,
        ),
      ),
    );
  }
}

class _FeedRow extends StatelessWidget {
  const _FeedRow({
    required this.rank,
    required this.title,
    required this.tag,
    required this.onTap,
    this.isAgent = false,
    this.onLongPress,
  });

  /// 序号；智能体行为 null，显示圆点。
  final int? rank;
  final String title;
  final String tag;
  final bool isAgent;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    final rankColor = isAgent
        ? p.agent
        : (rank ?? 99) <= 3
        ? p.accent
        : p.textMuted;
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 9),
        child: Row(
          children: [
            SizedBox(
              width: 18,
              child: rank == null
                  ? Center(
                      child: Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: p.agent,
                          shape: BoxShape.circle,
                        ),
                      ),
                    )
                  : Text(
                      '$rank',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: rankColor,
                      ),
                    ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, color: p.text),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              tag,
              style: TextStyle(
                fontSize: 10.5,
                color: isAgent ? p.agent : p.textMuted,
                fontWeight: isAgent ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
