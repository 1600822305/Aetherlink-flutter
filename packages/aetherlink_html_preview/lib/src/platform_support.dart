import 'package:flutter/foundation.dart';

/// flutter_inappwebview 在 Linux 没有实现；Web 端不在本方案范围内。
bool get isHtmlPreviewPlatformSupported {
  if (kIsWeb) return false;
  return switch (defaultTargetPlatform) {
    TargetPlatform.android ||
    TargetPlatform.iOS ||
    TargetPlatform.macOS ||
    TargetPlatform.windows => true,
    _ => false,
  };
}
