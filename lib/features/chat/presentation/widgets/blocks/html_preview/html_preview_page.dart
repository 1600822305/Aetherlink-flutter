import 'package:aetherlink_html_preview/aetherlink_html_preview.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:aetherlink_flutter/shared/widgets/app_toast.dart';

// 代码块只需要这两个判定；经由这里转出，包的 import 边界保持在本目录。
export 'package:aetherlink_html_preview/aetherlink_html_preview.dart'
    show isHtmlPreviewPlatformSupported, isHtmlPreviewable;

/// 全屏 HTML 预览：沙箱 WebView + 刷新 / JS 开关 / 源码 / 复制。
///
/// 由用户主动从代码块点开，所以 JS 默认开启；消息列表里永远不挂 WebView。
class HtmlPreviewPage extends StatefulWidget {
  const HtmlPreviewPage({
    required this.html,
    required this.onViewSource,
    super.key,
  });

  final String html;

  /// 打开源码视图（复用代码块的全屏查看器，由调用方提供）。
  final VoidCallback onViewSource;

  @override
  State<HtmlPreviewPage> createState() => _HtmlPreviewPageState();
}

class _HtmlPreviewPageState extends State<HtmlPreviewPage> {
  late final String _title = extractHtmlTitle(widget.html) ?? 'HTML 预览';
  bool _jsEnabled = true;
  int _runId = 0;
  double _progress = 0;

  void _rerun() => setState(() {
    _runId++;
    _progress = 0;
  });

  void _toggleJs() {
    setState(() {
      _jsEnabled = !_jsEnabled;
      _runId++;
      _progress = 0;
    });
    AppToast.info(context, _jsEnabled ? '已启用 JavaScript' : '已禁用 JavaScript');
  }

  Future<void> _confirmExternal(Uri url) async {
    final open = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('打开外部链接？'),
        content: SelectableText(
          url.toString(),
          style: const TextStyle(fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('在浏览器中打开'),
          ),
        ],
      ),
    );
    if (open != true) return;
    final ok = await launchUrl(url, mode: LaunchMode.externalApplication);
    if (!ok && mounted) AppToast.error(context, '无法打开链接');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final labelColor = isDark ? Colors.white70 : Colors.black54;
    final loading = _progress < 1;

    return Scaffold(
      backgroundColor: isDark
          ? const Color(0xFF1E1E1E)
          : const Color(0xFFFAFAFA),
      appBar: AppBar(
        backgroundColor: isDark
            ? const Color(0xFF282828)
            : const Color(0xFFF0F0F0),
        foregroundColor: labelColor,
        elevation: 0,
        leading: IconButton(
          icon: Icon(LucideIcons.arrowLeft, color: labelColor),
          tooltip: '返回',
          onPressed: () => Navigator.pop(context),
        ),
        title: Text(
          _title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: labelColor,
          ),
        ),
        actions: [
          IconButton(
            icon: Icon(LucideIcons.rotateCw, size: 18, color: labelColor),
            tooltip: '重新运行',
            onPressed: _rerun,
          ),
          IconButton(
            icon: Icon(
              _jsEnabled ? LucideIcons.zap : LucideIcons.zapOff,
              size: 18,
              color: _jsEnabled ? theme.colorScheme.primary : labelColor,
            ),
            tooltip: _jsEnabled ? '禁用 JavaScript' : '启用 JavaScript',
            onPressed: _toggleJs,
          ),
          IconButton(
            icon: Icon(LucideIcons.fileCode, size: 18, color: labelColor),
            tooltip: '查看源码',
            onPressed: widget.onViewSource,
          ),
          IconButton(
            icon: Icon(LucideIcons.copy, size: 18, color: labelColor),
            tooltip: '复制代码',
            onPressed: () => AppToast.copy(context, widget.html),
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(2),
          child: SizedBox(
            height: 2,
            child: loading
                ? LinearProgressIndicator(
                    value: _progress == 0 ? null : _progress,
                    minHeight: 2,
                    backgroundColor: Colors.transparent,
                  )
                : null,
          ),
        ),
      ),
      body: SafeArea(
        top: false,
        child: SandboxedHtmlView(
          // 换 key = 销毁重建：重新运行与切换 JS 都拿到干净的运行环境。
          key: ValueKey((_runId, _jsEnabled)),
          html: widget.html,
          javaScriptEnabled: _jsEnabled,
          onExternalLink: _confirmExternal,
          onProgress: (p) {
            if (mounted && p != _progress) setState(() => _progress = p);
          },
        ),
      ),
    );
  }
}
