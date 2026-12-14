import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

/// 宽屏顶部标签条里的一个标签。
class WideTab extends StatelessWidget {
  const WideTab({
    super.key,
    required this.title,
    required this.isAgent,
    required this.isSelected,
    required this.onTap,
    required this.onClose,
  });

  final String title;
  final bool isAgent;
  final bool isSelected;
  final VoidCallback onTap;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    const shape = BorderRadius.vertical(top: Radius.circular(10));
    return Padding(
      padding: const EdgeInsets.only(right: 2),
      child: Material(
        color: isSelected ? cs.surface : Colors.transparent,
        borderRadius: shape,
        child: InkWell(
          borderRadius: shape,
          onTap: onTap,
          child: SizedBox(
            width: 200,
            child: Row(
              children: [
                const SizedBox(width: 12),
                Icon(
                  isAgent ? LucideIcons.bot : LucideIcons.globe,
                  size: 14,
                  color: cs.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium,
                  ),
                ),
                IconButton(
                  tooltip: '关闭标签',
                  iconSize: 14,
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(LucideIcons.x),
                  onPressed: onClose,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
