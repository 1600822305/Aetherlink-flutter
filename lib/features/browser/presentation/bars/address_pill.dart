import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_url_format.dart';
import 'package:aetherlink_flutter/features/browser/application/browser_view.dart';
import 'package:aetherlink_flutter/features/browser/presentation/pages/browser_chrome.dart';

/// 地址胶囊：未编辑时显示域名/搜索词和安全状态（点按进入编辑），编辑时是输入框；
/// 右侧刷新/停止，底部细进度条。
class BrowserAddressPill extends StatelessWidget {
  const BrowserAddressPill({
    super.key,
    required this.chrome,
    required this.view,
    required this.height,
  });

  final BrowserChrome chrome;
  final BrowserView view;
  final double height;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final s = view.session;
    final editing = chrome.isEditing;
    final url = view.isHome ? null : chrome.browser.tabs.urlOf(view.id);
    final scheme = Uri.tryParse(url ?? '')?.scheme;
    final insecure = scheme == 'http';
    final secure =
        scheme == 'https' &&
        s != null &&
        s.failedUrl == null &&
        !chrome.browser.navigation.hasError(view.id);
    final display = browserDisplayOf(url);
    final showReload =
        !editing &&
        s != null &&
        !insecure &&
        !view.isWatching &&
        MediaQuery.sizeOf(context).width >= 380;
    final field = TextField(
      controller: chrome.address,
      focusNode: chrome.addressFocus,
      keyboardType: TextInputType.url,
      textInputAction: TextInputAction.go,
      autocorrect: false,
      style: theme.textTheme.bodyMedium,
      decoration: InputDecoration(
        isDense: true,
        border: InputBorder.none,
        hintText: '搜索或输入网址',
        hintStyle: theme.textTheme.bodyMedium?.copyWith(
          color: cs.onSurfaceVariant,
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        suffixIcon: editing
            ? IconButton(
                tooltip: '清空',
                icon: const Icon(LucideIcons.circleX, size: 16),
                onPressed: chrome.address.clear,
              )
            : null,
      ),
      onSubmitted: (value) => chrome.go(view.id, value),
    );
    return Container(
      height: height,
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.75),
        borderRadius: BorderRadius.circular(height / 2),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned.fill(child: Center(child: field)),
          if (!editing)
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: chrome.addressFocus.requestFocus,
                child: Container(
                  color: cs.surfaceContainerHighest,
                  padding: EdgeInsets.only(
                    left: 12,
                    right: showReload ? 40 : 12,
                  ),
                  alignment: Alignment.center,
                  child: _AddressDisplay(
                    display: display,
                    isSecure: secure,
                    isInsecure: insecure,
                  ),
                ),
              ),
            ),
          if (showReload)
            Positioned(
              right: 0,
              top: 0,
              bottom: 0,
              child: ValueListenableBuilder<double>(
                valueListenable: chrome.progress,
                builder: (context, progress, _) => IconButton(
                  tooltip: progress < 1 ? '停止加载' : '刷新',
                  iconSize: 16,
                  icon: Icon(
                    progress < 1 ? LucideIcons.x : LucideIcons.rotateCw,
                  ),
                  onPressed: () => chrome.userAction(
                    view.id,
                    progress < 1 ? () => chrome.stopLoading(s) : s.reload,
                  ),
                ),
              ),
            ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: ValueListenableBuilder<double>(
              valueListenable: chrome.progress,
              builder: (context, p, _) => p >= 1 || s == null
                  ? const SizedBox.shrink()
                  : LinearProgressIndicator(
                      value: p <= 0 ? null : p,
                      minHeight: 2,
                      backgroundColor: Colors.transparent,
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AddressDisplay extends StatelessWidget {
  const _AddressDisplay({
    required this.display,
    required this.isSecure,
    required this.isInsecure,
  });

  final String display;
  final bool isSecure;
  final bool isInsecure;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (isInsecure)
          Tooltip(
            message: 'HTTP 连接未加密，请勿输入敏感信息',
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(LucideIcons.triangleAlert, size: 14),
                const SizedBox(width: 3),
                Text(
                  '不安全',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: cs.onSurface,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          )
        else if (display.isNotEmpty)
          Icon(
            isSecure ? LucideIcons.lock : LucideIcons.globe,
            size: 13,
            color: cs.onSurfaceVariant,
          ),
        if (display.isNotEmpty) const SizedBox(width: 6),
        Flexible(
          child: Text(
            display.isEmpty ? '搜索或输入网址' : display,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: display.isEmpty ? cs.onSurfaceVariant : cs.onSurface,
            ),
          ),
        ),
      ],
    );
  }
}
