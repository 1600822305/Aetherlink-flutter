import 'dart:math' as math;

import 'package:flutter/material.dart';

/// 两层保持原始布局尺寸，只在绘制时按同一份拖动进度做变换。
class FloatingSidebarLayout extends StatelessWidget {
  const FloatingSidebarLayout({
    required this.width,
    required this.progress,
    required this.drawer,
    required this.content,
    required this.onDismiss,
    super.key,
  });

  static const double kScaleDelta = 0.05;

  final double width;
  final double progress;
  final Widget drawer;
  final Widget content;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final t = progress;
    final isClosed = t == 0;
    return ColoredBox(
      color: colors.surface,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned(
            top: 0,
            bottom: 0,
            left: 0,
            width: width,
            child: ExcludeFocus(
              excluding: isClosed,
              child: Offstage(
                offstage: isClosed,
                child: Transform.translate(
                  offset: Offset(-width * (1 - t), 0),
                  child: Transform.scale(
                    scale: 1 - kScaleDelta * (1 - t),
                    child: drawer,
                  ),
                ),
              ),
            ),
          ),
          IgnorePointer(
            child: ColoredBox(
              color: Colors.black.withValues(alpha: 0.2 * (1 - t)),
            ),
          ),
          Transform.translate(
            offset: Offset(width * t, 0),
            child: Transform.scale(
              scale: 1 - kScaleDelta * t,
              child: ExcludeSemantics(
                excluding: !isClosed,
                child: ExcludeFocus(
                  excluding: !isClosed,
                  child: _buildCard(context, colors),
                ),
              ),
            ),
          ),
          // 点击卡片及上下留白收起，拦截下层输入框和工具栏的点击。
          if (!isClosed)
            Positioned.fill(
              left: width * t,
              child: Semantics(
                button: true,
                label: MaterialLocalizations.of(
                  context,
                ).modalBarrierDismissLabel,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onDismiss,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildCard(BuildContext context, ColorScheme colors) {
    final t = progress;
    final isDark = colors.brightness == Brightness.dark;
    // 在不透明页面上叠加底色等价于降低内容透明度，避免暗色模式整页离屏合成。
    final tint = isDark
        ? Color.alphaBlend(
            Colors.white.withValues(alpha: 0.06 * t),
            colors.surface.withValues(alpha: 0.5 * t),
          )
        : colors.surface.withValues(alpha: 0.7 * t);
    final screenRadius =
        MediaQuery.displayCornerRadiiOf(context)?.topLeft.x ?? 0;
    final radius = screenRadius > 0 ? math.min(screenRadius, 36.0) : 32.0;
    // 让直角从屏幕边缘滑出时尽快过渡到完整圆角。
    final corners = BorderRadius.horizontal(
      left: Radius.circular(radius * math.min(1.0, t * 4)),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: corners,
        boxShadow: isDark || t == 0
            ? null
            : [
                for (final blur in const [8.0, 40.0])
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.1 * t),
                    blurRadius: blur,
                    offset: const Offset(4, 2),
                  ),
              ],
      ),
      child: ClipRRect(
        borderRadius: corners,
        clipBehavior: t == 0 ? Clip.none : Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            content,
            if (t > 0)
              IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: tint,
                    borderRadius: corners,
                    border: Border.all(
                      color: colors.outlineVariant.withValues(
                        alpha: (isDark ? 0.7 : 0.06) * t,
                      ),
                      width: 1 / MediaQuery.devicePixelRatioOf(context),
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
