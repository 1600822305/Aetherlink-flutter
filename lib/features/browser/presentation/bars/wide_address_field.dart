import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_view.dart';
import 'package:aetherlink_flutter/features/browser/presentation/bars/load_progress_line.dart';
import 'package:aetherlink_flutter/features/browser/presentation/bars/site_security_icon.dart';
import 'package:aetherlink_flutter/features/browser/presentation/pages/browser_chrome.dart';
import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';

/// 宽屏工具栏中间的灰底地址框：平时显示完整网址，点按就地编辑，联想面板
/// 由视口覆盖层显示。
class WideAddressField extends StatelessWidget {
  const WideAddressField({super.key, required this.chrome, required this.view});

  final BrowserChrome chrome;
  final BrowserView view;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    final s = view.session;
    final url = view.isHome ? null : chrome.browser.tabs.urlOf(view.id);
    final security = siteSecurityOf(
      url: url,
      isAgentTab: !view.isUserTab,
      isLoaded: s != null && s.failedUrl == null,
    );
    final style = TextStyle(fontSize: 13.5, color: p.text);
    return Container(
      height: 38,
      decoration: BoxDecoration(
        color: p.fill,
        borderRadius: BorderRadius.circular(BrowserMetrics.fieldRadius),
        border: chrome.isEditing
            ? Border.all(color: p.accent, width: 1.5)
            : null,
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Expanded(
            child: Row(
              children: [
                const SizedBox(width: 12),
                SiteSecurityIcon(security: security, size: 15),
                const SizedBox(width: 8),
                Expanded(
                  child: chrome.isEditing
                      ? TextField(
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
                        )
                      : GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: chrome.openSearch,
                          child: Text(
                            url == null || url.isEmpty ? '搜索或输入网址' : url,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: url == null || url.isEmpty
                                ? style.copyWith(color: p.textMuted)
                                : style,
                          ),
                        ),
                ),
                if (chrome.isEditing)
                  IconButton(
                    tooltip: '清空',
                    iconSize: 16,
                    color: p.textMuted,
                    icon: const Icon(LucideIcons.circleX),
                    onPressed: chrome.address.clear,
                  )
                else
                  const SizedBox(width: 12),
              ],
            ),
          ),
          LoadProgressLine(progress: chrome.progress, isActive: s != null),
        ],
      ),
    );
  }
}
