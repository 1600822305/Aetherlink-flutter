import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_home_preferences.dart';
import 'package:aetherlink_flutter/features/browser/presentation/dialogs/browser_sheet.dart';
import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';

/// 首页右上角「页面布局」：弹出悬浮卡片，用开关控制快捷网址、最近访问是否
/// 显示。不用 PopupMenu：它按固有宽度排版，放 SwitchListTile 会被截断，
/// 点开关还会把菜单一起关掉。
class PageLayoutButton extends StatelessWidget {
  const PageLayoutButton({super.key, required this.preferences});

  final BrowserHomePreferences preferences;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    return IconButton(
      tooltip: '页面布局',
      iconSize: 19,
      color: p.textSecondary,
      icon: const Icon(LucideIcons.slidersHorizontal),
      onPressed: () => showBrowserSheet<void>(
        context,
        builder: (sheet) => _PageLayoutSheet(preferences: preferences),
      ),
    );
  }
}

class _PageLayoutSheet extends StatelessWidget {
  const _PageLayoutSheet({required this.preferences});

  final BrowserHomePreferences preferences;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    return ListenableBuilder(
      listenable: preferences,
      builder: (context, _) => Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
              child: Text(
                '页面布局',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: p.text,
                ),
              ),
            ),
            _ToggleRow(
              icon: LucideIcons.layoutGrid,
              title: '快捷网址',
              subtitle: '首页显示收藏的常用网址',
              value: preferences.showQuickLinks,
              onChanged: preferences.setShowQuickLinks,
            ),
            _ToggleRow(
              icon: LucideIcons.history,
              title: '最近访问',
              subtitle: '首页显示浏览记录和智能体正在看的页面',
              value: preferences.showRecent,
              onChanged: preferences.setShowRecent,
            ),
          ],
        ),
      ),
    );
  }
}

class _ToggleRow extends StatelessWidget {
  const _ToggleRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    return SwitchListTile(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      secondary: Icon(icon, size: 20, color: p.textSecondary),
      title: Text(title, style: TextStyle(fontSize: 15, color: p.text)),
      subtitle: Text(
        subtitle,
        style: TextStyle(fontSize: 12, color: p.textMuted),
      ),
      value: value,
      onChanged: onChanged,
    );
  }
}
