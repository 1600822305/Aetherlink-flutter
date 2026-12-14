import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';

/// 首页描边搜索框：左侧当前搜索引擎（点按切换），中间占位文字（点按进入
/// 搜索页），右侧「粘贴并前往」。
class HomeSearchBox extends StatelessWidget {
  const HomeSearchBox({
    super.key,
    required this.engine,
    required this.onSearch,
    required this.onChooseEngine,
    required this.onPaste,
  });

  final String engine;
  final VoidCallback onSearch;
  final VoidCallback onChooseEngine;
  final ValueChanged<String> onPaste;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      height: 48,
      decoration: BoxDecoration(
        color: p.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: dark ? p.fillStrong : p.text, width: 1.5),
      ),
      child: Row(
        children: [
          InkWell(
            onTap: onChooseEngine,
            borderRadius: BorderRadius.circular(10),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
              child: Row(
                children: [
                  Text(
                    engine,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: p.textSecondary,
                    ),
                  ),
                  Icon(LucideIcons.chevronDown, size: 12, color: p.textMuted),
                ],
              ),
            ),
          ),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onSearch,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Text(
                  '搜索或输入网址',
                  style: TextStyle(fontSize: 14, color: p.textMuted),
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: '粘贴并前往',
            iconSize: 19,
            color: p.textSecondary,
            icon: const Icon(LucideIcons.clipboardPaste),
            onPressed: () async {
              final data = await Clipboard.getData(Clipboard.kTextPlain);
              final text = data?.text?.trim() ?? '';
              if (text.isEmpty) {
                onSearch();
              } else {
                onPaste(text);
              }
            },
          ),
        ],
      ),
    );
  }
}
