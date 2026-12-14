import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_home_preferences.dart';
import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';

/// 首页右上角「页面布局」：用开关控制快捷网址、最近访问是否显示。
class PageLayoutButton extends StatelessWidget {
  const PageLayoutButton({super.key, required this.preferences});

  final BrowserHomePreferences preferences;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    return PopupMenuButton<void>(
      tooltip: '页面布局',
      icon: Icon(
        LucideIcons.slidersHorizontal,
        size: 19,
        color: p.textSecondary,
      ),
      color: p.card,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      itemBuilder: (_) => [
        PopupMenuItem<void>(
          enabled: false,
          child: Text(
            '页面布局',
            style: TextStyle(fontSize: 12, color: p.textMuted),
          ),
        ),
        _toggle('快捷网址', () => preferences.showQuickLinks, (v) {
          preferences.setShowQuickLinks(v);
        }),
        _toggle('最近访问', () => preferences.showRecent, (v) {
          preferences.setShowRecent(v);
        }),
      ],
    );
  }

  PopupMenuItem<void> _toggle(
    String label,
    bool Function() value,
    ValueChanged<bool> onChanged,
  ) {
    return PopupMenuItem<void>(
      padding: EdgeInsets.zero,
      onTap: null,
      child: ListenableBuilder(
        listenable: preferences,
        builder: (context, _) => SwitchListTile(
          dense: true,
          title: Text(label),
          value: value(),
          onChanged: onChanged,
        ),
      ),
    );
  }
}
