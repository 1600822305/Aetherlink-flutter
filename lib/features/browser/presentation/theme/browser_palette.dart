import 'package:flutter/material.dart';

/// 浏览器的封闭调色板，参照小米浏览器实拍界面取色：
/// 蓝色只用于可操作元素与选中态；橙色只用于标识智能体；其余为中性灰。
@immutable
class BrowserPalette extends ThemeExtension<BrowserPalette> {
  const BrowserPalette({
    required this.accent,
    required this.agent,
    required this.secure,
    required this.page,
    required this.card,
    required this.fill,
    required this.fillStrong,
    required this.tabsBackground,
    required this.text,
    required this.textSecondary,
    required this.textMuted,
    required this.line,
  });

  static const Color kAccent = Color(0xFF3482FF);
  static const Color kAgent = Color(0xFFFF6900);
  static const Color kSecure = Color(0xFF2BB673);

  static const BrowserPalette light = BrowserPalette(
    accent: kAccent,
    agent: kAgent,
    secure: kSecure,
    page: Color(0xFFF7F7F7),
    card: Color(0xFFFFFFFF),
    fill: Color(0xFFF0F0F0),
    fillStrong: Color(0xFFE5E5E5),
    tabsBackground: Color(0xFFEDEDED),
    text: Color(0xFF1A1A1A),
    textSecondary: Color(0xFF666666),
    textMuted: Color(0xFFA6A6A6),
    line: Color(0x14000000),
  );

  static const BrowserPalette dark = BrowserPalette(
    accent: kAccent,
    agent: kAgent,
    secure: kSecure,
    page: Color(0xFF000000),
    card: Color(0xFF1C1C1E),
    fill: Color(0xFF2A2A2C),
    fillStrong: Color(0xFF38383A),
    tabsBackground: Color(0xFF111111),
    text: Color(0xFFF2F2F2),
    textSecondary: Color(0xFFA0A0A0),
    textMuted: Color(0xFF6B6B6B),
    line: Color(0x17FFFFFF),
  );

  final Color accent;
  final Color agent;
  final Color secure;

  /// 页面底色（多窗口、菜单内嵌卡片用）。
  final Color page;

  /// 卡片 / 栏 / 浮层底色。
  final Color card;

  /// 输入框、图标底、骨架占位。
  final Color fill;
  final Color fillStrong;
  final Color tabsBackground;
  final Color text;
  final Color textSecondary;
  final Color textMuted;
  final Color line;

  Color get accentSoft => accent.withValues(alpha: 0.12);
  Color get agentSoft => agent.withValues(alpha: 0.12);

  static BrowserPalette of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<BrowserPalette>() ??
        (theme.brightness == Brightness.dark ? dark : light);
  }

  @override
  BrowserPalette copyWith({Color? accent, Color? agent}) => BrowserPalette(
    accent: accent ?? this.accent,
    agent: agent ?? this.agent,
    secure: secure,
    page: page,
    card: card,
    fill: fill,
    fillStrong: fillStrong,
    tabsBackground: tabsBackground,
    text: text,
    textSecondary: textSecondary,
    textMuted: textMuted,
    line: line,
  );

  @override
  BrowserPalette lerp(BrowserPalette? other, double t) {
    if (other == null) return this;
    Color mix(Color a, Color b) => Color.lerp(a, b, t)!;
    return BrowserPalette(
      accent: mix(accent, other.accent),
      agent: mix(agent, other.agent),
      secure: mix(secure, other.secure),
      page: mix(page, other.page),
      card: mix(card, other.card),
      fill: mix(fill, other.fill),
      fillStrong: mix(fillStrong, other.fillStrong),
      tabsBackground: mix(tabsBackground, other.tabsBackground),
      text: mix(text, other.text),
      textSecondary: mix(textSecondary, other.textSecondary),
      textMuted: mix(textMuted, other.textMuted),
      line: mix(line, other.line),
    );
  }
}

/// 圆角与尺寸刻度，和预览稿保持一致。
abstract final class BrowserMetrics {
  static const double cardRadius = 16;
  static const double sheetRadius = 28;
  static const double fieldRadius = 12;
  static const double barHeight = 52;
  static const double titleBarHeight = 46;
  static const double iconSize = 23;
}
