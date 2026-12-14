import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

/// 多窗口里的标签卡片：标题栏 + 页面缩略图（无缩略图时显示首字母）。
class TabCard extends StatelessWidget {
  const TabCard({
    super.key,
    required this.title,
    required this.host,
    required this.isAgent,
    required this.isPaused,
    required this.isSelected,
    required this.thumbnail,
    required this.onTap,
    required this.onClose,
  });

  final String title;
  final String host;

  /// 智能体的标签，标题前显示机器人图标。
  final bool isAgent;

  /// 智能体标签已由用户接管或交给用户处理。
  final bool isPaused;
  final bool isSelected;
  final Uint8List? thumbnail;
  final VoidCallback onTap;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final letter = host.isEmpty ? '+' : host.characters.first.toUpperCase();
    final image = thumbnail;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        decoration: BoxDecoration(
          color: cs.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: isSelected ? cs.primary : cs.outlineVariant,
            width: isSelected ? 2 : 1,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.06),
              blurRadius: 10,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: 34,
              child: Row(
                children: [
                  const SizedBox(width: 10),
                  if (isAgent)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: Icon(
                        isPaused ? LucideIcons.user : LucideIcons.bot,
                        size: 13,
                        color: cs.primary,
                      ),
                    ),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    iconSize: 14,
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(LucideIcons.x),
                    onPressed: onClose,
                  ),
                ],
              ),
            ),
            Expanded(
              child: image != null
                  ? Image.memory(
                      image,
                      fit: BoxFit.cover,
                      alignment: Alignment.topCenter,
                      gaplessPlayback: true,
                    )
                  : ColoredBox(
                      color: cs.surfaceContainerHighest,
                      child: Center(
                        child: Text(
                          letter,
                          style: theme.textTheme.headlineMedium?.copyWith(
                            color: cs.onSurfaceVariant,
                            fontWeight: FontWeight.w700,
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
