import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_url_format.dart';
import 'package:aetherlink_flutter/features/browser/application/browser_view.dart';
import 'package:aetherlink_flutter/features/browser/presentation/bars/bar_icon_button.dart';
import 'package:aetherlink_flutter/features/browser/presentation/bars/load_progress_line.dart';
import 'package:aetherlink_flutter/features/browser/presentation/bars/site_security_icon.dart';
import 'package:aetherlink_flutter/features/browser/presentation/pages/browser_chrome.dart';
import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/browser/browser_library.dart';

/// 手机顶栏（小米国内版）：站点状态图标 + 网页标题，右侧收藏与刷新/停止，
/// 底部 2px 进度线。点标题进入搜索页。
class BrowserTitleBar extends StatelessWidget {
  const BrowserTitleBar({super.key, required this.chrome, required this.view});

  final BrowserChrome chrome;
  final BrowserView view;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    final tabs = chrome.browser.tabs;
    final s = view.session;
    final url = tabs.urlOf(view.id);
    final security = siteSecurityOf(
      url: url,
      isAgentTab: !view.isUserTab,
      isLoaded: s != null && s.failedUrl == null,
    );
    return Material(
      color: p.card,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: BrowserMetrics.titleBarHeight,
            child: Row(
              children: [
                Expanded(
                  child: InkWell(
                    onTap: chrome.openSearch,
                    child: Padding(
                      padding: const EdgeInsets.only(left: 16, right: 8),
                      child: Row(
                        children: [
                          SiteSecurityIcon(security: security),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              tabs.titleOf(view.id),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 14, color: p.text),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                _BookmarkButton(url: s?.lastUrl, title: s?.lastTitle),
                _ReloadButton(chrome: chrome, view: view),
                const SizedBox(width: 4),
              ],
            ),
          ),
          LoadProgressLine(progress: chrome.progress, isActive: s != null),
        ],
      ),
    );
  }
}

/// 网页下滑后的收起态：一行小字网址，点按展开。
class CompactUrlStrip extends StatelessWidget {
  const CompactUrlStrip({super.key, required this.chrome, required this.view});

  final BrowserChrome chrome;
  final BrowserView view;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    final url = chrome.browser.tabs.urlOf(view.id);
    final insecure = Uri.tryParse(url ?? '')?.scheme == 'http';
    return Material(
      color: p.card,
      child: InkWell(
        onTap: chrome.expandToolbar,
        child: SizedBox(
          height: 28,
          child: Center(
            child: Text(
              '${insecure ? '不安全 · ' : ''}${browserHostOf(url)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: p.textSecondary),
            ),
          ),
        ),
      ),
    );
  }
}

class _BookmarkButton extends StatelessWidget {
  const _BookmarkButton({required this.url, required this.title});

  final String? url;
  final String? title;

  @override
  Widget build(BuildContext context) {
    final p = BrowserPalette.of(context);
    final target = url != null && url!.startsWith('http') ? url : null;
    return ListenableBuilder(
      listenable: BrowserLibrary.instance,
      builder: (context, _) {
        final library = BrowserLibrary.instance;
        final marked = target != null && library.isBookmarked(target);
        return BarIconButton(
          tooltip: marked ? '取消收藏' : '收藏',
          size: 19,
          extent: 38,
          onTap: target == null
              ? null
              : () => library.toggleBookmark(target, title ?? ''),
          child: Icon(LucideIcons.star, color: marked ? p.accent : null),
        );
      },
    );
  }
}

class _ReloadButton extends StatelessWidget {
  const _ReloadButton({required this.chrome, required this.view});

  final BrowserChrome chrome;
  final BrowserView view;

  @override
  Widget build(BuildContext context) {
    final s = view.session;
    return ValueListenableBuilder<double>(
      valueListenable: chrome.progress,
      builder: (context, progress, _) {
        final loading = s != null && progress < 1;
        return BarIconButton(
          tooltip: loading ? '停止加载' : '刷新',
          icon: loading ? LucideIcons.x : LucideIcons.rotateCw,
          size: 19,
          extent: 38,
          onTap: s == null || view.isWatching
              ? null
              : () => chrome.userAction(
                  view.id,
                  loading ? () => chrome.stopLoading(s) : s.reload,
                ),
        );
      },
    );
  }
}
