import 'dart:io';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/presentation/dialogs/browser_confirm_dialog.dart';
import 'package:aetherlink_flutter/features/browser/presentation/library/empty_hint.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/browser/browser_library.dart';
import 'package:aetherlink_flutter/shared/widgets/app_toast.dart';

/// 资料库 · 下载页。
class DownloadsTab extends StatelessWidget {
  const DownloadsTab({super.key});

  @override
  Widget build(BuildContext context) {
    final library = BrowserLibrary.instance;
    return ListenableBuilder(
      listenable: library,
      builder: (context, _) {
        final items = library.downloads;
        if (items.isEmpty) return const BrowserEmptyHint('没有下载');
        return ListView.builder(
          itemCount: items.length,
          itemBuilder: (context, index) =>
              _DownloadTile(key: ValueKey(items[index].id), item: items[index]),
        );
      },
    );
  }
}

class _DownloadTile extends StatelessWidget {
  const _DownloadTile({super.key, required this.item});

  final BrowserDownload item;

  @override
  Widget build(BuildContext context) {
    final library = BrowserLibrary.instance;
    final theme = Theme.of(context);
    final d = item;
    return ListTile(
      onTap: d.status == BrowserDownloadStatus.done
          ? () => _open(context, d)
          : null,
      leading: Icon(switch (d.status) {
        BrowserDownloadStatus.running => LucideIcons.download,
        BrowserDownloadStatus.done => LucideIcons.fileCheck,
        BrowserDownloadStatus.failed => LucideIcons.fileX,
        BrowserDownloadStatus.cancelled => LucideIcons.ban,
      }, size: 20),
      title: Text(d.fileName, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: d.status == BrowserDownloadStatus.running
          ? Padding(
              padding: const EdgeInsets.only(top: 6),
              child: ValueListenableBuilder(
                valueListenable: library.downloadProgress,
                builder: (context, _, _) =>
                    LinearProgressIndicator(value: d.progress),
              ),
            )
          : Text(
              switch (d.status) {
                BrowserDownloadStatus.done =>
                  '${_formatSize(d.received)} · ${d.path ?? ''}'
                      '${d.error == null ? '' : '\n${d.error}'}',
                BrowserDownloadStatus.failed => '失败：${d.error ?? '未知错误'}',
                BrowserDownloadStatus.cancelled => '已取消',
                BrowserDownloadStatus.running => '',
              },
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall,
            ),
      trailing: d.status == BrowserDownloadStatus.running
          ? IconButton(
              tooltip: '取消',
              icon: const Icon(LucideIcons.x, size: 18),
              onPressed: () => library.cancelDownload(d.id),
            )
          : PopupMenuButton<String>(
              onSelected: (v) => _onAction(context, v),
              itemBuilder: (_) => [
                if (d.status == BrowserDownloadStatus.done &&
                    (d.contentUri != null ||
                        (d.path != null && File(d.path!).existsSync())))
                  const PopupMenuItem(value: 'open', child: Text('打开')),
                if (d.path != null)
                  const PopupMenuItem(value: 'copy', child: Text('复制文件路径')),
                const PopupMenuItem(value: 'remove', child: Text('从列表移除')),
                if (d.path != null)
                  const PopupMenuItem(value: 'delete', child: Text('删除文件')),
              ],
            ),
    );
  }

  Future<void> _open(BuildContext context, BrowserDownload d) async {
    final error = await BrowserLibrary.instance.openDownload(d);
    if (error != null && context.mounted) AppToast.error(context, error);
  }

  Future<void> _onAction(BuildContext context, String action) async {
    final library = BrowserLibrary.instance;
    final d = item;
    if (action == 'open') {
      await _open(context, d);
    } else if (action == 'copy' && d.path != null) {
      await AppToast.copy(context, d.path!, message: '文件路径已复制');
    } else if (action == 'remove') {
      await library.removeDownload(d.id);
    } else if (action == 'delete') {
      if (!await showBrowserConfirmDialog(
        context,
        title: '删除文件',
        message: '删除文件「${d.fileName}」？此操作无法撤销。',
        confirmLabel: '删除',
      )) {
        return;
      }
      await library.removeDownload(d.id, deleteFile: true);
    }
  }
}

String _formatSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
}
