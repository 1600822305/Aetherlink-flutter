import 'package:flutter/material.dart';

import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';

/// 小米式悬浮底部卡片：左右下各留 8px，大圆角，顶部一条拖动条。
/// 菜单、确认框、搜索引擎选择、资料库都用这个外框，保证同一种浮层语言。
Future<T?> showBrowserSheet<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  bool showHandle = true,
}) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    elevation: 0,
    builder: (sheet) {
      final p = BrowserPalette.of(sheet);
      return SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
          child: Material(
            color: p.card,
            borderRadius: BorderRadius.circular(BrowserMetrics.sheetRadius),
            clipBehavior: Clip.antiAlias,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (showHandle)
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      margin: const EdgeInsets.only(top: 8, bottom: 6),
                      decoration: BoxDecoration(
                        color: p.fillStrong,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                Flexible(child: builder(sheet)),
              ],
            ),
          ),
        ),
      );
    },
  );
}
