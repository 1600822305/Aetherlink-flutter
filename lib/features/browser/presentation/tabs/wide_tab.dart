import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';

/// 宽屏顶部标签条里的一个标签。智能体标签用橙色机器人；主导中再加一个
/// 橙点代替关闭按钮（旁观中不能关）。
class WideTab extends StatelessWidget {
  const WideTab({
    super.key,
    required this.title,
    required this.isAgent,
    required this.isAgentActive,
    required this.isSelected,
    required this.onTap,
    required this.onClose,
  });

  final String title;
  final bool isAgent;
  final bool isAgentActive;
  final bool isSelected;
  final VoidCallback onTap;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    const shape = BorderRadius.vertical(top: Radius.circular(12));
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: Material(
        color: isSelected ? p.card : Colors.transparent,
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
                  color: isAgent ? p.agent : p.textSecondary,
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: isSelected ? p.text : p.textSecondary,
                    ),
                  ),
                ),
                if (isAgentActive)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: p.agent,
                        shape: BoxShape.circle,
                      ),
                    ),
                  )
                else
                  IconButton(
                    tooltip: '关闭标签',
                    iconSize: 14,
                    color: p.textSecondary,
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
