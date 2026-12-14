import 'package:aetherlink_browser/aetherlink_browser.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_view.dart';
import 'package:aetherlink_flutter/features/browser/presentation/controls/browser_pill_button.dart';
import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';

/// 共驾胶囊：谁在主导当前标签，以及切换控制权的按钮。「接管」「交回」都是
/// 用户要做的操作，所以按钮用蓝色；橙色只留给智能体的头像。
///
/// 只在智能体标签、或智能体交给用户处理的标签上显示；用户自己的标签和首页
/// 不显示（见 [maybe]）。
class CoDriveCapsule extends StatelessWidget {
  const CoDriveCapsule._({
    required this.view,
    required this.manager,
    required this.info,
    required this.isFloating,
  });

  final BrowserView view;
  final BrowserSessionManager manager;
  final BrowserSessionInfo info;

  /// 手机上悬浮在网页底部（带投影）；宽屏上嵌在工具栏下方。
  final bool isFloating;

  static CoDriveCapsule? maybe({
    required BrowserView view,
    required BrowserSessionManager manager,
    bool isFloating = true,
  }) {
    final info = view.info;
    if (view.isHome || info == null) return null;
    if (view.isUserTab && info.ownership == SessionOwnership.user) return null;
    return CoDriveCapsule._(
      view: view,
      manager: manager,
      info: info,
      isFloating: isFloating,
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    final note = info.handOffNote;
    final (
      IconData icon,
      String title,
      String detail,
      String action,
      VoidCallback onTap,
    ) = switch (info.ownership) {
      SessionOwnership.agent => (
        LucideIcons.bot,
        '智能体正在操作',
        '你在旁观，操作网页请先接管',
        '接管',
        () => manager.userClaim(view.id),
      ),
      SessionOwnership.delegatedToUser => (
        LucideIcons.hand,
        '智能体请你接手',
        note == null || note.isEmpty ? '处理完后交回，它会继续任务' : note,
        '交回',
        () => manager.takeOver(view.id),
      ),
      SessionOwnership.user => (
        LucideIcons.user,
        '你已接管',
        '智能体已暂停，交回后继续',
        '交回',
        () => manager.takeOver(view.id),
      ),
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
                  Text(
                    detail,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: p.textSecondary),
                  ),
                ],
              ),
            ),
            BrowserPillButton(label: action, onPressed: onTap),
            const SizedBox(width: 7),
          ],
        ),
      ),
    );
  }
}
