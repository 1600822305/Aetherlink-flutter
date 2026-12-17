import 'dart:io';

import 'package:aetherlink_html_preview/aetherlink_html_preview.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:aetherlink_flutter/features/chat/application/message_export_service.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/chat_input_bar/chat_input_bar.dart';
import 'package:aetherlink_flutter/shared/widgets/app_toast.dart';
import 'html_fix_prompt.dart';
import 'html_versions.dart';

// 代码块只需要这两个判定；经由这里转出，包的 import 边界保持在本目录。
export 'package:aetherlink_html_preview/aetherlink_html_preview.dart'
    show isHtmlPreviewPlatformSupported, isHtmlPreviewable;

enum _PreviewDevice {
  fit('自适应', null, LucideIcons.maximize2),
  phone('手机 375', 375, LucideIcons.smartphone),
  tablet('平板 768', 768, LucideIcons.tablet),
  desktop('桌面 1280', 1280, LucideIcons.monitor);

  const _PreviewDevice(this.label, this.width, this.icon);

  final String label;
  final int? width;
  final IconData icon;
}

enum _MoreAction {
  toggleJs,
  viewSource,
  copy,
  saveFile,
  openOrShare,
  screenshot,
}

bool get _isDesktop =>
    Platform.isWindows || Platform.isMacOS || Platform.isLinux;

/// 全屏 HTML 预览：沙箱 WebView + 控制台 / 设备宽度 / 导出。
///
/// 由用户主动从代码块点开，所以 JS 默认开启；消息列表里永远不挂 WebView。
class HtmlPreviewPage extends StatefulWidget {
  const HtmlPreviewPage({
    required this.versions,
    required this.onViewCode,
    super.key,
  });

  /// 同一页面在对话里的各个版本；没有历史时只有当前这一份。
  final HtmlVersionSet versions;

  /// 打开代码查看器（复用代码块的全屏查看器，由调用方提供）：查看源码传
  /// `html`，对比版本传 `diff`。[BuildContext] 是预览页自己的，调用方用它推
  /// 路由——打开预览的代码块此时可能已经被销毁。
  final void Function(BuildContext context, String code, String language)
  onViewCode;

  @override
  State<HtmlPreviewPage> createState() => _HtmlPreviewPageState();
}

class _HtmlPreviewPageState extends State<HtmlPreviewPage> {
  late int _index = widget.versions.currentIndex;
  final HtmlConsoleLog _console = HtmlConsoleLog();
  HtmlPreviewHandle? _handle;
  bool _jsEnabled = true;
  bool _consoleOpen = false;
  _PreviewDevice _device = _PreviewDevice.fit;
  int _runId = 0;
  double _progress = 0;

  /// 版本列表每行的「+N −M 行」。第一次打开列表时放进后台 isolate 一次算完并
  /// 缓存；列表先出来，算好后再补上数字，不在 build 里同步跑 diff。
  Future<List<({int added, int removed})?>>? _deltas;

  Future<List<({int added, int removed})?>> _versionDeltas() =>
      _deltas ??= compute(computeHtmlVersionDeltas, [
        for (final v in widget.versions.versions) v.html,
      ]).catchError((Object _) {
        // 统计只是锦上添花：后台计算失败就不显示数字，并允许下次重试。
        _deltas = null;
        return List<({int added, int removed})?>.filled(
          widget.versions.versions.length,
          null,
        );
      });

  String get _html => widget.versions.versions[_index].html;
  String? get _docTitle => extractHtmlTitle(_html);

  @override
  void dispose() {
    _console.dispose();
    super.dispose();
  }

  void _switchVersion(int index) {
    if (index == _index) return;
    setState(() {
      _index = index;
      _runId++;
      _progress = 0;
    });
  }

  void _compareWithPrevious(int index) {
    if (!mounted) return;
    final vs = widget.versions.versions;
    if (index <= 0) return;
    final diff = buildHtmlVersionDiff(vs[index - 1].html, vs[index].html);
    if (diff.isEmpty) {
      AppToast.info(context, '与上一版内容相同');
      return;
    }
    widget.onViewCode(context, diff, 'diff');
  }

  Future<void> _showVersions() async {
    final set = widget.versions;
    final picked = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => _VersionSheet(
        set: set,
        selected: _index,
        deltas: _versionDeltas(),
        onCompare: (i) {
          Navigator.pop(ctx);
          _compareWithPrevious(i);
        },
      ),
    );
    if (picked != null && mounted) _switchVersion(picked);
  }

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

  String _fileStem() {
    final base = (_docTitle ?? 'page')
        .replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    final stem = base.isEmpty ? 'page' : base;
    final short = stem.length > 40 ? stem.substring(0, 40) : stem;
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${short}_${now.year}${two(now.month)}${two(now.day)}_'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}';
  }

  Future<File> _writeTemp(String name, {String? text, Uint8List? bytes}) async {
    final dir = Directory(
      p.join((await getTemporaryDirectory()).path, 'html_preview_exports'),
    );
    await dir.create(recursive: true);
    final file = File(p.join(dir.path, name));
    if (bytes != null) {
      await file.writeAsBytes(bytes);
    } else {
      await file.writeAsString(text ?? '');
    }
    return file;
  }

  Future<void> _saveFile() async {
    try {
      final saved = await saveExportTextFile(_html, '${_fileStem()}.html', [
        'html',
      ]);
      if (saved && mounted) AppToast.success(context, '已保存');
    } catch (e) {
      if (mounted) AppToast.error(context, '保存失败：$e');
    }
  }

  /// 桌面端用系统默认浏览器打开；移动端没法把 file:// 交给别的 App，
  /// 走系统分享，由用户选浏览器或文件管理器。
  Future<void> _openOrShare() async {
    try {
      final file = await _writeTemp('${_fileStem()}.html', text: _html);
      if (_isDesktop) {
        final ok = await launchUrl(Uri.file(file.path));
        if (!ok && mounted) AppToast.error(context, '无法打开浏览器');
      } else {
        await SharePlus.instance.share(
          ShareParams(
            files: [XFile(file.path, mimeType: 'text/html')],
            subject: _docTitle,
          ),
        );
      }
    } catch (e) {
      if (mounted) AppToast.error(context, '操作失败：$e');
    }
  }

  Future<void> _screenshot() async {
    final handle = _handle;
    if (handle == null) {
      AppToast.info(context, '页面还没加载好');
      return;
    }
    final bytes = await handle.takeScreenshot();
    if (!mounted) return;
    if (bytes == null || bytes.isEmpty) {
      AppToast.error(context, '截图失败（当前平台可能不支持）');
      return;
    }
    final name = '${_fileStem()}.png';
    try {
      if (_isDesktop) {
        final path = await FilePicker.saveFile(
          dialogTitle: '保存截图',
          fileName: name,
          type: FileType.custom,
          allowedExtensions: ['png'],
          bytes: bytes,
        );
        if (path == null) return;
        // 桌面端 FilePicker.saveFile 不写入 bytes，需要手动写。
        await File(path).writeAsBytes(bytes);
        if (mounted) AppToast.success(context, '截图已保存');
      } else {
        final file = await _writeTemp(name, bytes: bytes);
        await SharePlus.instance.share(
          ShareParams(files: [XFile(file.path, mimeType: 'image/png')]),
        );
      }
    } catch (e) {
      if (mounted) AppToast.error(context, '保存截图失败：$e');
    }
  }

  void _sendErrorsToAi() {
    final errors = _console.format(
      levels: {HtmlConsoleLevel.error, HtmlConsoleLevel.warning},
    );
    if (errors.isEmpty) return;
    final prompt = buildHtmlFixPrompt(
      errors: errors,
      source: _html,
      title: _docTitle,
    );
    final hook = ChatInputBar.insertTextHook;
    if (hook == null) {
      AppToast.copy(context, prompt, message: '当前没有输入框，已复制修复请求');
      return;
    }
    final navigator = Navigator.of(context);
    navigator.pop();
    hook(prompt);
    AppToast.success(navigator.context, '已插入输入框，确认后发送');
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

  void _onMore(_MoreAction action) {
    switch (action) {
      case _MoreAction.toggleJs:
        _toggleJs();
      case _MoreAction.viewSource:
        widget.onViewCode(context, _html, 'html');
      case _MoreAction.copy:
        AppToast.copy(context, _html);
      case _MoreAction.saveFile:
        _saveFile();
      case _MoreAction.openOrShare:
        _openOrShare();
      case _MoreAction.screenshot:
        _screenshot();
    }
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
          _docTitle ?? 'HTML 预览',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: labelColor,
          ),
        ),
        actions: [
          if (widget.versions.hasHistory)
            TextButton(
              onPressed: _showVersions,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 32),
                foregroundColor: labelColor,
              ),
              child: Text(
                'v${_index + 1}/${widget.versions.versions.length}',
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          IconButton(
            icon: Icon(LucideIcons.rotateCw, size: 18, color: labelColor),
            tooltip: '重新运行',
            onPressed: _rerun,
          ),
          ListenableBuilder(
            listenable: _console,
            builder: (context, _) {
              final errors = _console.errorCount;
              return IconButton(
                tooltip: _consoleOpen ? '关闭控制台' : '控制台',
                onPressed: () => setState(() => _consoleOpen = !_consoleOpen),
                icon: Badge(
                  isLabelVisible: errors > 0,
                  label: Text(errors > 99 ? '99+' : '$errors'),
                  child: Icon(
                    LucideIcons.squareTerminal,
                    size: 18,
                    color: _consoleOpen
                        ? theme.colorScheme.primary
                        : labelColor,
                  ),
                ),
              );
            },
          ),
          PopupMenuButton<_PreviewDevice>(
            tooltip: '设备宽度',
            icon: Icon(_device.icon, size: 18, color: labelColor),
            initialValue: _device,
            onSelected: (d) => setState(() => _device = d),
            itemBuilder: (_) => [
              for (final d in _PreviewDevice.values)
                PopupMenuItem(
                  value: d,
                  child: _MenuRow(
                    icon: d.icon,
                    label: d.label,
                    selected: d == _device,
                  ),
                ),
            ],
          ),
          PopupMenuButton<_MoreAction>(
            tooltip: '更多',
            icon: Icon(
              LucideIcons.ellipsisVertical,
              size: 18,
              color: labelColor,
            ),
            onSelected: _onMore,
            itemBuilder: (_) => [
              PopupMenuItem(
                value: _MoreAction.toggleJs,
                child: _MenuRow(
                  icon: _jsEnabled ? LucideIcons.zapOff : LucideIcons.zap,
                  label: _jsEnabled ? '禁用 JavaScript' : '启用 JavaScript',
                ),
              ),
              const PopupMenuItem(
                value: _MoreAction.viewSource,
                child: _MenuRow(icon: LucideIcons.fileCode, label: '查看源码'),
              ),
              const PopupMenuItem(
                value: _MoreAction.copy,
                child: _MenuRow(icon: LucideIcons.copy, label: '复制代码'),
              ),
              const PopupMenuDivider(),
              const PopupMenuItem(
                value: _MoreAction.saveFile,
                child: _MenuRow(icon: LucideIcons.save, label: '保存为 HTML 文件'),
              ),
              PopupMenuItem(
                value: _MoreAction.openOrShare,
                child: _isDesktop
                    ? const _MenuRow(
                        icon: LucideIcons.externalLink,
                        label: '在浏览器中打开',
                      )
                    : const _MenuRow(
                        icon: LucideIcons.share2,
                        label: '分享 HTML 文件',
                      ),
              ),
              const PopupMenuItem(
                value: _MoreAction.screenshot,
                child: _MenuRow(icon: LucideIcons.camera, label: '截图'),
              ),
            ],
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
        child: LayoutBuilder(
          builder: (context, constraints) {
            final consoleHeight = (constraints.maxHeight * 0.38)
                .clamp(140.0, 360.0)
                .toDouble();
            return Column(
              children: [
                Expanded(child: _buildPreviewArea(isDark)),
                if (_consoleOpen)
                  SizedBox(
                    height: consoleHeight,
                    child: _ConsolePanel(
                      log: _console,
                      isDark: isDark,
                      onSendToAi: _sendErrorsToAi,
                      onClose: () => setState(() => _consoleOpen = false),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  /// 目标宽度放得下 → 居中按该宽度显示；放不下 → 铺满并让页面按目标宽度
  /// 排版（移动端整体缩放）。始终保持同一棵 widget 结构，切换「自适应」与
  /// 放得下的宽度时 WebView 不重建、页面状态不丢。
  Widget _buildPreviewArea(bool isDark) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final target = _device.width;
        final fits = target == null || target <= constraints.maxWidth;
        final override = fits ? null : target;
        final boxWidth = fits && target != null
            ? target.toDouble()
            : constraints.maxWidth;
        final framed = boxWidth < constraints.maxWidth;
        final edge = isDark ? Colors.white12 : Colors.black12;
        return ColoredBox(
          color: framed
              ? (isDark ? const Color(0xFF151515) : const Color(0xFFE8E8E8))
              : Colors.transparent,
          child: Align(
            alignment: Alignment.topCenter,
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border.symmetric(
                  vertical: BorderSide(
                    color: framed ? edge : Colors.transparent,
                  ),
                ),
              ),
              child: SizedBox(
                width: boxWidth,
                height: constraints.maxHeight,
                child: SandboxedHtmlView(
                  // 换 key = 销毁重建：重新运行、切 JS、改排版宽度都拿到干净环境。
                  key: ValueKey((_runId, _index, _jsEnabled, override)),
                  html: _html,
                  javaScriptEnabled: _jsEnabled,
                  viewportWidth: override,
                  onExternalLink: _confirmExternal,
                  onCreated: (handle) {
                    _handle = handle;
                    _console.clear();
                  },
                  onConsoleMessage: _console.add,
                  onProgress: (v) {
                    if (mounted && v != _progress) {
                      setState(() => _progress = v);
                    }
                  },
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _MenuRow extends StatelessWidget {
  const _MenuRow({
    required this.icon,
    required this.label,
    this.selected = false,
  });

  final IconData icon;
  final String label;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final color = selected ? Theme.of(context).colorScheme.primary : null;
    return Row(
      children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: 10),
        Text(label, style: TextStyle(fontSize: 14, color: color)),
      ],
    );
  }
}

class _ConsolePanel extends StatelessWidget {
  const _ConsolePanel({
    required this.log,
    required this.isDark,
    required this.onSendToAi,
    required this.onClose,
  });

  final HtmlConsoleLog log;
  final bool isDark;
  final VoidCallback onSendToAi;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final border = isDark ? Colors.white12 : Colors.black12;
    final labelColor = isDark ? Colors.white70 : Colors.black54;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1A1A1A) : Colors.white,
        border: Border(top: BorderSide(color: border)),
      ),
      child: ListenableBuilder(
        listenable: log,
        builder: (context, _) {
          final entries = log.entries;
          final errors = log.errorCount;
          final warnings = log.warningCount;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                height: 36,
                padding: const EdgeInsets.only(left: 12, right: 4),
                decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: border)),
                ),
                child: Row(
                  children: [
                    Text(
                      '控制台',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: labelColor,
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (errors > 0)
                      _CountChip(count: errors, color: Colors.red.shade400),
                    if (warnings > 0)
                      _CountChip(count: warnings, color: Colors.amber.shade700),
                    const Spacer(),
                    if (errors > 0)
                      TextButton.icon(
                        onPressed: onSendToAi,
                        icon: const Icon(LucideIcons.wrench, size: 14),
                        label: const Text(
                          '发给 AI 修复',
                          style: TextStyle(fontSize: 12),
                        ),
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                        ),
                      ),
                    _PanelIcon(
                      icon: LucideIcons.copy,
                      tooltip: '复制日志',
                      color: labelColor,
                      onTap: entries.isEmpty
                          ? null
                          : () => AppToast.copy(context, log.format()),
                    ),
                    _PanelIcon(
                      icon: LucideIcons.trash2,
                      tooltip: '清空',
                      color: labelColor,
                      onTap: entries.isEmpty ? null : log.clear,
                    ),
                    _PanelIcon(
                      icon: LucideIcons.x,
                      tooltip: '关闭',
                      color: labelColor,
                      onTap: onClose,
                    ),
                  ],
                ),
              ),
              Expanded(
                child: entries.isEmpty
                    ? Center(
                        child: Text(
                          '暂无输出',
                          style: TextStyle(fontSize: 12, color: labelColor),
                        ),
                      )
                    : ListView.builder(
                        // reverse：新消息贴底，且滚到底部时自动跟随。
                        reverse: true,
                        itemCount:
                            entries.length + (log.droppedCount > 0 ? 1 : 0),
                        itemBuilder: (context, i) {
                          if (i == entries.length) {
                            return _droppedNotice(labelColor);
                          }
                          final e = entries[entries.length - 1 - i];
                          return _ConsoleRow(
                            entry: e,
                            border: border,
                            mono: theme.textTheme.bodySmall,
                          );
                        },
                      ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _droppedNotice(Color color) => Padding(
    padding: const EdgeInsets.all(8),
    child: Text(
      '已省略较早的 ${log.droppedCount} 条',
      textAlign: TextAlign.center,
      style: TextStyle(fontSize: 11, color: color),
    ),
  );
}

class _ConsoleRow extends StatelessWidget {
  const _ConsoleRow({required this.entry, required this.border, this.mono});

  final HtmlConsoleEntry entry;
  final Color border;
  final TextStyle? mono;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final (Color fg, Color? bg, IconData? icon) = switch (entry.level) {
      HtmlConsoleLevel.error => (
        Colors.red.shade400,
        Colors.red.withValues(alpha: 0.08),
        LucideIcons.circleX,
      ),
      HtmlConsoleLevel.warning => (
        Colors.amber.shade800,
        Colors.amber.withValues(alpha: 0.10),
        LucideIcons.triangleAlert,
      ),
      HtmlConsoleLevel.debug => (
        cs.onSurface.withValues(alpha: 0.5),
        null,
        null,
      ),
      _ => (cs.onSurface.withValues(alpha: 0.85), null, null),
    };
    return Container(
      color: bg,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      foregroundDecoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: border, width: 0.5)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 18,
            child: icon == null
                ? null
                : Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Icon(icon, size: 12, color: fg),
                  ),
          ),
          Expanded(
            child: SelectableText(
              entry.message,
              style: (mono ?? const TextStyle()).copyWith(
                fontFamily: 'monospace',
                fontFamilyFallback: const ['monospace'],
                fontSize: 12,
                height: 1.4,
                color: fg,
              ),
            ),
          ),
          if (entry.count > 1)
            Padding(
              padding: const EdgeInsets.only(left: 6),
              child: _CountChip(count: entry.count, color: fg, prefix: '×'),
            ),
        ],
      ),
    );
  }
}

class _CountChip extends StatelessWidget {
  const _CountChip({
    required this.count,
    required this.color,
    this.prefix = '',
  });

  final int count;
  final Color color;
  final String prefix;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(right: 4),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        '$prefix$count',
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

class _PanelIcon extends StatelessWidget {
  const _PanelIcon({
    required this.icon,
    required this.tooltip,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final Color color;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onTap,
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 30, height: 30),
      icon: Icon(
        icon,
        size: 14,
        color: onTap == null ? color.withValues(alpha: 0.35) : color,
      ),
    );
  }
}

class _VersionSheet extends StatelessWidget {
  const _VersionSheet({
    required this.set,
    required this.selected,
    required this.deltas,
    required this.onCompare,
  });

  final HtmlVersionSet set;
  final int selected;
  final Future<List<({int added, int removed})?>> deltas;
  final ValueChanged<int> onCompare;

  static String _time(DateTime? t) {
    if (t == null) return '';
    String two(int v) => v.toString().padLeft(2, '0');
    final local = t.toLocal();
    final now = DateTime.now();
    final hm = '${two(local.hour)}:${two(local.minute)}';
    final sameDay =
        local.year == now.year &&
        local.month == now.month &&
        local.day == now.day;
    return sameDay ? hm : '${two(local.month)}-${two(local.day)} $hm';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.55);
    final versions = set.versions;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.6,
        ),
        child: FutureBuilder<List<({int added, int removed})?>>(
          future: deltas,
          builder: (context, snapshot) {
            final computed = snapshot.data;
            return ListView.builder(
              shrinkWrap: true,
              itemCount: versions.length,
              itemBuilder: (context, row) {
                // 新版本在上。
                final i = versions.length - 1 - row;
                final v = versions[i];
                final delta = computed != null && i < computed.length
                    ? computed[i]
                    : null;
                final meta = [
                  _time(v.createdAt),
                  if (v.modelName != null && v.modelName!.isNotEmpty)
                    v.modelName!,
                  if (delta != null) '+${delta.added} −${delta.removed} 行',
                ].where((e) => e.isNotEmpty).join(' · ');
                final isSelected = i == selected;
                return ListTile(
                  selected: isSelected,
                  onTap: () => Navigator.pop(context, i),
                  leading: CircleAvatar(
                    radius: 14,
                    backgroundColor: isSelected
                        ? theme.colorScheme.primary
                        : theme.colorScheme.onSurface.withValues(alpha: 0.08),
                    child: Text(
                      'v${i + 1}',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: isSelected
                            ? theme.colorScheme.onPrimary
                            : theme.colorScheme.onSurface,
                      ),
                    ),
                  ),
                  title: Text(
                    i == versions.length - 1 ? '最新版本' : '版本 ${i + 1}',
                    style: const TextStyle(fontSize: 14),
                  ),
                  subtitle: meta.isEmpty
                      ? null
                      : Text(
                          meta,
                          style: TextStyle(fontSize: 12, color: muted),
                        ),
                  trailing: i == 0
                      ? null
                      : IconButton(
                          tooltip: '与上一版对比',
                          icon: const Icon(LucideIcons.gitCompare, size: 18),
                          onPressed: () => onCompare(i),
                        ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}
