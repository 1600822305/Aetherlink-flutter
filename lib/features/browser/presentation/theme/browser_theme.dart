import 'package:flutter/material.dart';

import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';

// 应用提供的是 M2 角色；未指定的 M3 容器色会回退到纯主色或 surface。
// 浏览器自己的配色走 [BrowserPalette]，这里的 colorScheme 只服务于沿用
// Material 默认样式的控件（ListTile、TextField、开关等）。
ThemeData browserTheme(ThemeData base) {
  final cs = base.colorScheme;
  final text = base.textTheme;
  Color tint(Color color, double opacity) =>
      Color.alphaBlend(color.withValues(alpha: opacity), cs.surface);
  final dark = base.brightness == Brightness.dark;
  final control = tint(cs.onSurface, dark ? 0.10 : 0.06);
  final accentPanel = tint(cs.primary, dark ? 0.22 : 0.10);
  final line = tint(cs.onSurface, dark ? 0.18 : 0.12);
  final accent = _readable(cs.primary, cs.surface, cs.onSurface);
  final secondary = _readable(cs.onSurfaceVariant, control, cs.onSurface);
  final scheme = cs.copyWith(
    primaryContainer: accentPanel,
    onPrimaryContainer: cs.onSurface,
    secondaryContainer: accentPanel,
    onSecondaryContainer: cs.onSurface,
    surfaceContainerLow: base.scaffoldBackgroundColor,
    surfaceContainer: tint(cs.onSurface, 0.035),
    surfaceContainerHigh: tint(cs.onSurface, 0.055),
    surfaceContainerHighest: control,
    onSurfaceVariant: secondary,
    outlineVariant: line,
  );
  return base.copyWith(
    colorScheme: scheme,
    extensions: [
      ...base.extensions.values.where((e) => e is! BrowserPalette),
      dark ? BrowserPalette.dark : BrowserPalette.light,
    ],
    switchTheme: base.switchTheme.copyWith(
      trackColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? BrowserPalette.kAccent : null,
      ),
    ),
    dividerColor: line,
    iconTheme: base.iconTheme.copyWith(color: cs.onSurface),
    textTheme: text.copyWith(
      bodySmall: text.bodyMedium?.copyWith(fontSize: 12, color: secondary),
      labelSmall: text.labelMedium?.copyWith(fontSize: 12, color: cs.onSurface),
    ),
    listTileTheme: base.listTileTheme.copyWith(
      iconColor: secondary,
      textColor: cs.onSurface,
      titleTextStyle: text.bodyLarge?.copyWith(
        fontSize: 15,
        color: cs.onSurface,
      ),
      subtitleTextStyle: text.bodyMedium?.copyWith(
        fontSize: 12,
        color: secondary,
      ),
      minLeadingWidth: 22,
      horizontalTitleGap: 12,
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(foregroundColor: accent),
    ),
    bottomSheetTheme: base.bottomSheetTheme.copyWith(
      backgroundColor: cs.surface,
      modalBackgroundColor: cs.surface,
      dragHandleColor: line,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
    ),
    dialogTheme: base.dialogTheme.copyWith(
      backgroundColor: cs.surface,
      titleTextStyle: text.titleMedium?.copyWith(
        color: cs.onSurface,
        fontWeight: FontWeight.w600,
      ),
      contentTextStyle: text.bodyMedium?.copyWith(color: secondary),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
  );
}

Color _readable(Color preferred, Color background, Color fallback) {
  final bg = background.computeLuminance();
  for (var step = 0; step < 10; step++) {
    final candidate = Color.lerp(preferred, fallback, step / 10)!;
    final fg = candidate.computeLuminance();
    final contrast = fg > bg
        ? (fg + 0.05) / (bg + 0.05)
        : (bg + 0.05) / (fg + 0.05);
    if (contrast >= 4.5) return candidate;
  }
  return fallback;
}
