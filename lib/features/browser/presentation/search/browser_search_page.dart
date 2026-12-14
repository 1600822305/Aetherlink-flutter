import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_view.dart';
import 'package:aetherlink_flutter/features/browser/presentation/pages/browser_chrome.dart';
import 'package:aetherlink_flutter/features/browser/presentation/search/search_suggestions.dart';
import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';

/// 手机搜索页（小米式）：顶部灰底输入框 + 蓝字「取消 / 搜索」，下面是联想。
/// 盖在网页之上而不是替换它，WebView 保持挂载。
class BrowserSearchPage extends StatelessWidget {
  const BrowserSearchPage({
    super.key,
    required this.chrome,
    required this.view,
  });

  final BrowserChrome chrome;
  final BrowserView view;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    return Material(
      color: p.card,
      child: SafeArea(
        bottom: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 6, 10),
              child: Row(
                children: [
                  Expanded(
                    child: _SearchField(chrome: chrome, view: view),
                  ),
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: chrome.address,
                    builder: (context, value, _) {
                      final text = value.text.trim();
                      return TextButton(
                        style: TextButton.styleFrom(
                          foregroundColor: p.accent,
                          textStyle: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        onPressed: text.isEmpty
                            ? chrome.closeSearch
                            : () => chrome.go(view.id, text),
                        child: Text(text.isEmpty ? '取消' : '搜索'),
                      );
                    },
                  ),
                ],
              ),
            ),
            Expanded(
              child: SearchSuggestions(chrome: chrome, view: view),
            ),
          ],
        ),
      ),
    );
  }
}

class _SearchField extends StatelessWidget {
  const _SearchField({required this.chrome, required this.view});

  final BrowserChrome chrome;
  final BrowserView view;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    final style = TextStyle(fontSize: 14, color: p.text);
    return Container(
      height: 40,
      padding: const EdgeInsets.only(left: 12),
      decoration: BoxDecoration(
        color: p.fill,
        borderRadius: BorderRadius.circular(BrowserMetrics.fieldRadius),
      ),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: chrome.address,
              focusNode: chrome.addressFocus,
              autofocus: true,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.go,
              autocorrect: false,
              style: style,
              cursorColor: p.accent,
              decoration: InputDecoration.collapsed(
                hintText: '搜索或输入网址',
                hintStyle: style.copyWith(color: p.textMuted),
              ),
              onSubmitted: (value) => chrome.go(view.id, value),
            ),
          ),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: chrome.address,
            builder: (context, value, _) => value.text.isEmpty
                ? const SizedBox(width: 12)
                : IconButton(
                    tooltip: '清空',
                    iconSize: 17,
                    color: p.textMuted,
                    icon: const Icon(LucideIcons.circleX),
                    onPressed: chrome.address.clear,
                  ),
          ),
        ],
      ),
    );
  }
}
