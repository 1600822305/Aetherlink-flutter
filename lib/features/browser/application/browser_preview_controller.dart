import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_tabs_controller.dart';

/// 多窗口卡片的页面缩略图。只在多窗口打开期间截图，最多缓存 24 张。
class BrowserPreviewController {
  BrowserPreviewController({required this.tabs});

  static const int _kMaxThumbnails = 24;

  final BrowserTabsController tabs;

  /// 缩略图有更新时递增，多窗口据此局部重建。
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  final Map<String, Uint8List> _thumbs = {};
  final Set<String> _taking = {};
  final Map<String, int> _pageRevision = {};
  bool _disposed = false;

  /// 多窗口是否打开；关闭后进行中的截图结果直接丢弃。
  bool isActive = false;

  Uint8List? thumbnailOf(String id) => _thumbs[id];

  /// 页面网址变了：旧缩略图作废，进行中的截图也不再采用。
  void invalidate(String id) {
    _pageRevision[id] = (_pageRevision[id] ?? 0) + 1;
    _thumbs.remove(id);
  }

  void forget(String id) {
    _thumbs.remove(id);
    _pageRevision.remove(id);
  }

  void clear() => _thumbs.clear();

  /// 打开多窗口时：当前标签总是重截，其余缺图的依次补齐。
  void captureAll(String? currentId) {
    if (currentId != null) unawaited(capture(currentId));
    unawaited(_fill(currentId));
  }

  Future<void> _fill(String? currentId) async {
    for (final info in tabs.manager.sessionInfos) {
      if (_disposed || !isActive) return;
      if (info.id != currentId && !_thumbs.containsKey(info.id)) {
        await capture(info.id);
      }
    }
  }

  Future<void> capture(String id) async {
    final session = tabs.liveSession(id);
    if (session == null || !_taking.add(id)) return;
    final pageRevision = _pageRevision[id];
    try {
      final bytes = await session.thumbnail(width: 480);
      if (_disposed ||
          !isActive ||
          bytes == null ||
          bytes.isEmpty ||
          tabs.liveSession(id) != session ||
          pageRevision != _pageRevision[id]) {
        return;
      }
      _thumbs.remove(id);
      _thumbs[id] = bytes;
      if (_thumbs.length > _kMaxThumbnails) _thumbs.remove(_thumbs.keys.first);
      revision.value++;
    } finally {
      _taking.remove(id);
    }
  }

  void dispose() {
    _disposed = true;
    revision.dispose();
  }
}
