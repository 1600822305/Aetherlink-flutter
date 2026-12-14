import 'package:aetherlink_browser/aetherlink_browser.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_view.dart';
import 'package:aetherlink_flutter/features/browser/presentation/controls/browser_pill_button.dart';
import 'package:aetherlink_flutter/features/browser/presentation/pages/browser_chrome.dart';
import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/browser/browser_agent_activity.dart';

/// 共驾胶囊：谁在主导当前标签、智能体正在做哪一步，以及切换控制权的按钮。
/// 「接管」「交回」是用户要做的操作，用蓝色；橙色只留给智能体的头像。
/// 右侧「回到对话」直接回智能体话题。
///
/// 只在智能体标签、或智能体交给用户处理的标签上显示；用户自己的标签和首页
/// 不显示（见 [maybe]）。
class CoDriveCapsule extends StatelessWidget {
  const CoDriveCapsule._({
    required this.chrome,
    required this.view,
    required this.info,
    required this.isFloating,
  });

  final BrowserChrome chrome;
  final BrowserView view;
  final BrowserSessionInfo info;

  /// 手机上悬浮在网页底部（带投影）；宽屏上嵌在工具栏下方。
  final bool isFloating;

  static CoDriveCapsule? maybe({
    required BrowserChrome chrome,
    required BrowserView view,
    bool isFloating = true,
  }) {
    final info = view.info;
    if (view.isHome || info == null) return null;
    if (view.isUserTab && info.ownership == SessionOwnership.user) return null;
    return CoDriveCapsule._(
      chrome: chrome,
      view: view,
      info: info,
      isFloating: isFloating,
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    final note = info.handOffNote;
    final agentDriving = info.ownership == SessionOwnership.agent;
    final (
      IconData icon,
      String title,
      String action,
      VoidCallback onTap,
    ) = switch (info.ownership) {
      SessionOwnership.agent => (
        LucideIcons.bot,
        '智能体正在操作',
        '接管',
        () => chrome.claim(view.id),
      ),
      SessionOwnership.delegatedToUser => (
        LucideIcons.hand,
        '智能体请你接手',
        '交回',
        () => chrome.handBack(view.id),
      ),
      SessionOwnership.user => (
        LucideIcons.user,
        '你已接管',
        '交回',
        () => chrome.handBack(view.id),
      ),
    };
    final staticDetail = switch (info.ownership) {
      SessionOwnership.agent => '你在旁观，操作网页请先接管',
      SessionOwnership.delegatedToUser =>
        note == null || note.isEmpty ? '处理完点交回，它会自动继续' : note,
      SessionOwnership.user => '智能体已暂停，点交回后它会继续',
    };
    return Material(
      color: p.card,
      elevation: isFloating ? 6 : 0,
      shadowColor: Colors.black26,
      shape: StadiumBorder(
        side: isFloating ? BorderSide(color: p.line) : BorderSide.none,
      ),
      child: SizedBox(
        height: 52,
        child: Row(
          children: [
            const SizedBox(width: 8),
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(color: p.agent, shape: BoxShape.circle),
              child: Icon(icon, size: 18, color: Colors.white),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: p.text,
                    ),
                  ),
                  if (agentDriving)
                    ListenableBuilder(
                      listenable: BrowserAgentActivity.instance,
                      builder: (context, _) =>
                          _Detail(_activityText(view.id) ?? staticDetail),
                    )
                  else
                    _Detail(staticDetail),
                ],
              ),
            ),
            IconButton(
              tooltip: '回到对话',
              iconSize: 19,
              color: p.textSecondary,
              visualDensity: VisualDensity.compact,
              icon: const Icon(LucideIcons.messageCircle),
              onPressed: chrome.backToChat,
            ),
            BrowserPillButton(label: action, onPressed: onTap),
            const SizedBox(width: 7),
          ],
        ),
      ),
    );
  }

  static String? _activityText(String sessionId) {
    final action = BrowserAgentActivity.instance.of(sessionId);
    if (action == null) return null;
    return '${action.label} · 第 ${action.step} 步';
  }
}

class _Detail extends StatelessWidget {
  const _Detail(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    return Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 11.5, color: p.textSecondary),
    );
  }
}
