import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

/// 显示时才按块编号从库里读原图的 [ImageProvider]。只有解码后的位图进
/// [ImageCache]，图片原文读完即弃，不随聊天状态常驻内存。
@immutable
class StoredImage extends ImageProvider<StoredImage> {
  const StoredImage(this.blockId, this.load);

  final String blockId;

  /// 按编号取图片的 base64，取不到返回 null。
  final Future<String?> Function(String blockId) load;

  /// 比这更长的 base64 放到后台解码，避免卡住界面。
  static const int _kInlineDecodeLength = 256 * 1024;

  @override
  Future<StoredImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    StoredImage key,
    ImageDecoderCallback decode,
  ) => MultiFrameImageStreamCompleter(
    codec: _decode(decode),
    scale: 1,
    debugLabel: 'StoredImage($blockId)',
  );

  Future<ui.Codec> _decode(ImageDecoderCallback decode) async {
    try {
      final encoded = await load(blockId);
      if (encoded == null) throw StateError('图片数据不存在：$blockId');
      // 传顶层函数而不是闭包：闭包会把 this（连着数据库）一起带过去而报错。
      final bytes = encoded.length > _kInlineDecodeLength
          ? await compute(base64Decode, encoded)
          : base64Decode(encoded);
      return await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
    } catch (_) {
      // 与 NetworkImage 一致：失败的结果不留在缓存里，下次显示时重试。
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(this));
      rethrow;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is StoredImage && other.blockId == blockId;

  @override
  int get hashCode => blockId.hashCode;
}
