import 'package:aetherlink_browser/aetherlink_browser.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_view.dart';

/// 共驾状态条：谁在主导当前标签，以及切换控制权的按钮。
///
/// 只在智能体标签、或智能体交给用户处理的标签上显示；用户自己的标签和首页
/// 不显示（见 [maybe]）。
class CoDriveStatusChip extends StatelessWidget {
  const CoDriveStatusChip._({
    required this.view,
    required this.manager,
    required this.info,
  });

  final BrowserView view;
  final BrowserSessionManager manager;
  final BrowserSessionInfo info;

  /// 当前标签需要状态条时返回组件，否则返回 null（布局据此决定是否留位置）。
  static CoDriveStatusChip? maybe({
    required BrowserView view,
    required BrowserSessionManager manager,
  }) {
    final info = view.info;
    if (view.isHome || info == null) return null;
    if (view.isUserTab && info.ownership == SessionOwnership.user) return null;
    return CoDriveStatusChip._(view: view, manager: manager, info: info);
  }

  @override
  Widget build(BuildContext context) {
    final note = info.handOffNote;
    final (
      IconData icon,
      String label,
      String action,
      VoidCallback onTap,
    ) = switch (info.ownership) {
      SessionOwnership.agent => (
        LucideIcons.bot,
        '旁观中 · 智能体可继续操作',
        '接管',
        () => manager.userClaim(view.id),
      ),
      SessionOwnership.delegatedToUser => (
        LucideIcons.hand,
        note == null || note.isEmpty ? '智能体请你接手处理' : '智能体请你处理：$note',
        '交回给智能体',
        () => manager.takeOver(view.id),
      ),
      SessionOwnership.user => (
        LucideIcons.user,
        '你已接管，智能体已暂停',
        '交回给智能体',
        () => manager.takeOver(view.id),
      ),
    };
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: view.isWatching ? cs.surfaceContainerHigh : cs.secondaryContainer,
      borderRadius: BorderRadius.circular(20),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 4, 0),
        child: Row(
          children: [
            Icon(icon, size: 16, color: cs.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: cs.onSurface),
              ),
            ),
            TextButton(
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
              onPressed: onTap,
              child: Text(action),
            ),
          ],
        ),
      ),
    );
  }
}
