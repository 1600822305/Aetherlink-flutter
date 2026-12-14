import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';

/// 网页标题前的站点状态图标：安全盾牌（绿）、不安全警示、智能体机器人（橙）、
/// 或普通地球。
enum SiteSecurity { secure, insecure, agent, neutral }

class SiteSecurityIcon extends StatelessWidget {
  const SiteSecurityIcon({super.key, required this.security, this.size = 16});

  final SiteSecurity security;
  final double size;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    final (IconData icon, Color color, String tip) = switch (security) {
      SiteSecurity.secure => (LucideIcons.shieldCheck, p.secure, '安全连接'),
      SiteSecurity.insecure => (
        LucideIcons.triangleAlert,
        p.textSecondary,
        'HTTP 连接未加密，请勿输入敏感信息',
      ),
      SiteSecurity.agent => (LucideIcons.bot, p.agent, '智能体的标签'),
      SiteSecurity.neutral => (LucideIcons.globe, p.textMuted, ''),
    };
    final glyph = Icon(icon, size: size, color: color);
    return tip.isEmpty ? glyph : Tooltip(message: tip, child: glyph);
  }
}

/// 由网址和当前状态推出图标。智能体主导时优先显示机器人。
SiteSecurity siteSecurityOf({
  required String? url,
  required bool isAgentTab,
  required bool isLoaded,
}) {
  if (isAgentTab) return SiteSecurity.agent;
  final scheme = Uri.tryParse(url ?? '')?.scheme;
  if (scheme == 'http') return SiteSecurity.insecure;
  if (scheme == 'https' && isLoaded) return SiteSecurity.secure;
  return SiteSecurity.neutral;
}
