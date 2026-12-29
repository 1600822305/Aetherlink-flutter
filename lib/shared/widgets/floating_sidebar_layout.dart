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
    final screenRadius =
        MediaQuery.displayCornerRadiiOf(context)?.topLeft.x ?? 0;
    final radius = screenRadius > 0 ? math.min(screenRadius, 36.0) : 32.0;
    // 让直角从屏幕边缘滑出时尽快过渡到完整圆角。
    final corner = radius * math.min(1.0, t * 4);
    final pixel = 1 / MediaQuery.devicePixelRatioOf(context);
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
                child: _transform(
                  dx: -width * (1 - t),
                  scale: 1 - kScaleDelta * (1 - t),
                  child: drawer,
                ),
              ),
            ),
          ),
          IgnorePointer(
            child: CustomPaint(
              painter: _DrawerScrim(
                width: width,
                progress: t,
                corner: corner,
                pixel: pixel,
                isOpaque: colors.surface.a == 1,
              ),
            ),
          ),
          _transform(
            dx: width * t,
            scale: 1 - kScaleDelta * t,
            child: ExcludeSemantics(
              excluding: !isClosed,
              child: ExcludeFocus(
                excluding: !isClosed,
                child: _buildCard(colors, corner, pixel),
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

  // 单独的纯平移会下传为子树的绘制偏移。合并后保持裁剪和缓存层的
  // 局部坐标稳定，仍然是先围绕中心缩放，再水平移动。
  Widget _transform({
    required double dx,
    required double scale,
    required Widget child,
  }) => Transform(
    alignment: Alignment.center,
    transform: Matrix4.diagonal3Values(scale, scale, 1)
      ..setTranslationRaw(dx, 0, 0),
    child: child,
  );

  Widget _buildCard(ColorScheme colors, double corner, double pixel) {
    final t = progress;
    final isDark = colors.brightness == Brightness.dark;
    // 在不透明页面上叠加底色等价于降低内容透明度，避免暗色模式整页离屏合成。
    final tint = isDark
        ? Color.alphaBlend(
            Colors.white.withValues(alpha: 0.06 * t),
            colors.surface.withValues(alpha: 0.5 * t),
          )
        : colors.surface.withValues(alpha: 0.7 * t);
    final corners = BorderRadius.horizontal(left: Radius.circular(corner));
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
                      width: pixel,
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

class _DrawerScrim extends CustomPainter {
  const _DrawerScrim({
    required this.width,
    required this.progress,
    required this.corner,
    required this.pixel,
    required this.isOpaque,
  });

  final double width;
  final double progress;
  final double corner;
  final double pixel;
  final bool isOpaque;

  @override
  void paint(Canvas canvas, Size size) {
    if (progress == 1 || (isOpaque && progress == 0)) return;
    final bounds = Offset.zero & size;
    final paint = Paint()
      ..color = Colors.black.withValues(alpha: 0.2 * (1 - progress));
    if (isOpaque) {
      // 卡片先居中缩放再向右平移。避开左侧圆角并留一个物理像素给抗锯齿，
      // 裁掉完全被不透明底色挡住的区域，不引入额外离屏图层。
      final shrink = FloatingSidebarLayout.kScaleDelta * progress / 2;
      final dx = size.width * shrink;
      final dy = size.height * shrink;
      final translation = width * progress;
      final covered = Rect.fromLTRB(
        translation + dx + corner,
        dy,
        translation + size.width - dx,
        size.height - dy,
      ).intersect(bounds).deflate(pixel);
      if (!covered.isEmpty) {
        canvas.drawDRRect(
          RRect.fromRectAndRadius(bounds, Radius.zero),
          RRect.fromRectAndRadius(covered, Radius.zero),
          paint,
        );
        return;
      }
    }
    canvas.drawRect(bounds, paint);
  }

  @override
  bool shouldRepaint(_DrawerScrim oldDelegate) =>
      width != oldDelegate.width ||
      progress != oldDelegate.progress ||
      corner != oldDelegate.corner ||
      pixel != oldDelegate.pixel ||
      isOpaque != oldDelegate.isOpaque;
}
