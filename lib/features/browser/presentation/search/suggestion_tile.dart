import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';

/// 联想列表的一行：图标、标题（命中部分标蓝）、副标题，右侧 ↖ 只填入输入框。
class SuggestionTile extends StatelessWidget {
  const SuggestionTile({
    super.key,
    required this.icon,
    required this.title,
    required this.query,
    required this.onTap,
    this.subtitle,
    this.onFill,
  });

  final IconData icon;
  final String title;
  final String? subtitle;

  /// 用于标出 [title] 中与输入相同的片段（不区分大小写）。
  final String query;
  final VoidCallback onTap;
  final VoidCallback? onFill;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        child: Row(
          children: [
            Icon(icon, size: 17, color: p.textMuted),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text.rich(
                    _highlight(title, query, p),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 14, color: p.text),
                  ),
                  if (subtitle != null && subtitle!.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Text(
                        subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, color: p.textMuted),
                      ),
                    ),
                ],
              ),
            ),
            if (onFill != null)
              IconButton(
                tooltip: '填入输入框',
                iconSize: 16,
                color: p.textMuted,
                visualDensity: VisualDensity.compact,
                icon: const Icon(LucideIcons.arrowUpLeft),
                onPressed: onFill,
              ),
          ],
        ),
      ),
    );
  }
}

TextSpan _highlight(String text, String query, BrowserPalette p) {
  final q = query.trim().toLowerCase();
  final at = q.isEmpty ? -1 : text.toLowerCase().indexOf(q);
  if (at < 0) return TextSpan(text: text);
  return TextSpan(
    children: [
      TextSpan(text: text.substring(0, at)),
      TextSpan(
        text: text.substring(at, at + q.length),
        style: TextStyle(color: p.accent),
      ),
      TextSpan(text: text.substring(at + q.length)),
    ],
  );
}
