import 'package:flutter/material.dart';

import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';

/// 胶囊按钮：主操作蓝底白字，次操作灰底。确认框、共驾胶囊、错误页共用。
class BrowserPillButton extends StatelessWidget {
  const BrowserPillButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.isPrimary = true,
    this.height = 38,
    this.expand = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool isPrimary;
  final double height;

  /// 撑满可用宽度（确认框底部的两个按钮）。
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    final enabled = onPressed != null;
    final background = isPrimary ? p.accent : p.fill;
    final foreground = isPrimary ? Colors.white : p.text;
    final button = Material(
      color: enabled ? background : background.withValues(alpha: 0.4),
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onPressed,
        child: Container(
          height: height,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 18),
          child: Text(
            label,
            maxLines: 1,
            style: TextStyle(
              color: foreground,
              fontSize: height >= 44 ? 15 : 13.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
    return expand ? SizedBox(width: double.infinity, child: button) : button;
  }
}
