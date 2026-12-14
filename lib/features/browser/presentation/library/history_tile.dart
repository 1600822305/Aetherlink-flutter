import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_url_format.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/browser/browser_library.dart';

/// 一条浏览历史：起始页的"最近访问"和资料库的历史页共用。
class HistoryTile extends StatelessWidget {
  const HistoryTile({
    super.key,
    required this.entry,
    required this.onTap,
    required this.onRemove,
  });

  final BrowserHistoryEntry entry;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      leading: const Icon(LucideIcons.history, size: 18),
      title: Text(
        entry.title.isEmpty ? entry.url : entry.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        '${browserRawHostOf(entry.url)} · ${browserTimeLabel(entry.visitedAt)}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall,
      ),
      trailing: IconButton(
        tooltip: '删除',
        icon: const Icon(LucideIcons.x, size: 16),
        onPressed: onRemove,
      ),
      onTap: onTap,
    );
  }
}

/// 访问时间：刚刚 / N 分钟前 / 今天 HH:mm / M/D HH:mm。
String browserTimeLabel(DateTime t, {DateTime? now}) {
  final current = now ?? DateTime.now();
  final d = current.difference(t);
  String hm() =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  if (d.inMinutes < 1) return '刚刚';
  if (d.inHours < 1) return '${d.inMinutes} 分钟前';
  if (d.inDays < 1 && current.day == t.day) return '今天 ${hm()}';
  return '${t.month}/${t.day} ${hm()}';
}
