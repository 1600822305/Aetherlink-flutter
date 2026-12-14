import 'dart:typed_data';

import 'package:aetherlink_browser/aetherlink_browser.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';

/// 多窗口卡片（小米式）：头部站点首字母 + 标题 + ×，下面整块缩略图；
/// 当前标签 3px 蓝描边。智能体卡片的 × 换成锁（不能直接关），缩略图左下角
/// 标出它的控制状态。
class TabCard extends StatelessWidget {
  const TabCard({
    super.key,
    required this.title,
    required this.host,
    required this.isSelected,
    required this.thumbnail,
    required this.onTap,
    required this.onClose,
    this.ownership,
  });

  final String title;
  final String host;
  final bool isSelected;
  final Uint8List? thumbnail;
  final VoidCallback onTap;
  final VoidCallback onClose;

  /// 智能体标签的控制状态；用户自己的标签为 null。
  final SessionOwnership? ownership;

  bool get _isAgent => ownership != null;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    final letter = host.isEmpty ? '+' : host.characters.first.toUpperCase();
    final image = thumbnail;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        decoration: BoxDecoration(
          color: p.card,
          borderRadius: BorderRadius.circular(BrowserMetrics.cardRadius),
          border: isSelected ? Border.all(color: p.accent, width: 3) : null,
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
                  Container(
                    width: 17,
                    height: 17,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: p.fillStrong,
                      shape: BoxShape.circle,
                    ),
                    child: Text(
                      letter,
                      style: TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.w700,
                        color: p.text,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: p.text),
                    ),
                  ),
                  IconButton(
                    tooltip: _isAgent ? '智能体的标签，接管后才能关闭' : '关闭',
                    iconSize: 15,
                    visualDensity: VisualDensity.compact,
                    color: _isAgent ? p.agent : p.textSecondary,
                    icon: Icon(
                      _isAgent ? LucideIcons.lockKeyhole : LucideIcons.x,
                    ),
                    onPressed: onClose,
                  ),
                ],
              ),
            ),
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (image != null)
                    Image.memory(
                      image,
                      fit: BoxFit.cover,
                      alignment: Alignment.topCenter,
                      gaplessPlayback: true,
                    )
                  else
                    ColoredBox(
                      color: p.fill,
                      child: Center(
                        child: Text(
                          letter,
                          style: TextStyle(
                            fontSize: 28,
                            fontWeight: FontWeight.w700,
                            color: p.textMuted,
                          ),
                        ),
                      ),
                    ),
                  if (ownership case final owner?)
                    Positioned(left: 6, bottom: 6, child: TabOwnerTag(owner)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 智能体卡片左下角的状态小标签：操作中（橙底）/ 已交给你、你已接管（白底）。
class TabOwnerTag extends StatelessWidget {
  const TabOwnerTag(this.ownership, {super.key});

  final SessionOwnership ownership;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    final active = ownership == SessionOwnership.agent;
    final (IconData icon, String label) = switch (ownership) {
      SessionOwnership.agent => (LucideIcons.bot, '操作中'),
      SessionOwnership.delegatedToUser => (LucideIcons.hand, '已交给你'),
      SessionOwnership.user => (LucideIcons.user, '你已接管'),
    };
    final foreground = active ? Colors.white : p.text;
    return Container(
      height: 22,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: active ? p.agent : p.card,
        borderRadius: BorderRadius.circular(11),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: foreground),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              color: foreground,
            ),
          ),
        ],
      ),
    );
  }
}
