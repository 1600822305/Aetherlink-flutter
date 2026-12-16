import 'dart:async';
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'console_log.dart';
import 'html_document.dart';
import 'navigation_policy.dart';
import 'platform_support.dart';
import 'webview_config.dart';
import 'windows_environment.dart';

/// 一次无头渲染的结果：截图 + 渲染期间的控制台输出。
@immutable
class HtmlSnapshot {
  const HtmlSnapshot({
    required this.image,
    required this.mimeType,
    required this.width,
    required this.height,
    required this.console,
    required this.loadTimedOut,
  });

  final Uint8List image;
  final String mimeType;
  final int width;
  final int height;
  final List<HtmlConsoleEntry> console;

  /// 等待 onLoadStop 超时（页面可能卡在外部资源上），截的是超时那一刻的样子。
  final bool loadTimedOut;
}

class HtmlSnapshotException implements Exception {
  const HtmlSnapshotException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 在离屏 WebView 里跑一遍 [html]，截图并收集控制台输出。供智能体自检用。
///
/// 与可见预览同一套沙箱：同样的 CSP、同样锁死的设置、同样拦截一切导航。
/// alert/confirm/prompt 自动应答并记进控制台，免得无头页面卡死在对话框上。
/// 只截 [fullPage] 时整页（高度封顶 6 倍宽），否则截 [viewportHeight] 一屏。
Future<HtmlSnapshot> renderHtmlSnapshot(
  String html, {
  int width = 390,
  int viewportHeight = 844,
  bool fullPage = true,
  Duration settle = const Duration(milliseconds: 800),
  Duration loadTimeout = const Duration(seconds: 15),
  int jpegQuality = 80,
}) async {
  if (!isHtmlPreviewPlatformSupported) {
    throw const HtmlSnapshotException(
      '当前平台不支持 HTML 渲染（仅 Android/iOS/macOS/Windows）',
    );
  }
  final environment = await HtmlPreviewWindowsEnvironment.instance.get();
  final log = HtmlConsoleLog(maxEntries: 200);
  final created = Completer<InAppWebViewController>();
  final loaded = Completer<void>();
  var initialLoad = true;

  void note(String kind, String? message) =>
      log.add(HtmlConsoleLevel.info, '[$kind] ${message ?? ''}');

  final headless = HeadlessInAppWebView(
    webViewEnvironment: environment,
    initialSize: Size(width.toDouble(), viewportHeight.toDouble()),
    initialData: htmlPreviewInitialData(prepareHtmlForPreview(html)),
    initialSettings: htmlPreviewWebViewSettings(javaScriptEnabled: true),
    onWebViewCreated: (controller) {
      if (!created.isCompleted) created.complete(controller);
    },
    shouldOverrideUrlLoading: (_, action) async {
      final r = classifyNavigationAction(action, isInitialLoad: initialLoad);
      if (r.decision == HtmlPreviewNavigation.allow) {
        return NavigationActionPolicy.ALLOW;
      }
      if (r.decision == HtmlPreviewNavigation.openExternally) {
        note('navigation blocked', r.url?.toString());
      }
      return NavigationActionPolicy.CANCEL;
    },
    onCreateWindow: (_, __) async => false,
    onPermissionRequest: (_, request) async => denyAllPermissions(request),
    onConsoleMessage: (_, message) =>
        log.add(htmlConsoleLevelOf(message.messageLevel), message.message),
    onJsAlert: (_, request) async {
      note('alert', request.message);
      return JsAlertResponse(
        handledByClient: true,
        action: JsAlertResponseAction.CONFIRM,
      );
    },
    onJsConfirm: (_, request) async {
      note('confirm', request.message);
      return JsConfirmResponse(
        handledByClient: true,
        action: JsConfirmResponseAction.CANCEL,
      );
    },
    onJsPrompt: (_, request) async {
      note('prompt', request.message);
      return JsPromptResponse(
        handledByClient: true,
        action: JsPromptResponseAction.CANCEL,
      );
    },
    onLoadStop: (_, __) {
      initialLoad = false;
      if (!loaded.isCompleted) loaded.complete();
    },
  );

  try {
    await headless.run();
    final controller = await created.future.timeout(
      const Duration(seconds: 10),
      onTimeout: () => throw const HtmlSnapshotException('WebView 创建超时'),
    );
    final timedOut = !await loaded.future
        .then((_) => true)
        .timeout(loadTimeout, onTimeout: () => false);
    await Future<void>.delayed(settle);

    var height = viewportHeight.toDouble();
    if (fullPage) {
      final content = await controller.getContentHeight() ?? 0;
      if (content > 0) {
        height = content.toDouble().clamp(height, width * 6.0);
      }
      if (height != viewportHeight) {
        await headless.setSize(Size(width.toDouble(), height));
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
    }

    final bytes = await controller.takeScreenshot(
      screenshotConfiguration: ScreenshotConfiguration(
        compressFormat: CompressFormat.JPEG,
        quality: jpegQuality,
      ),
    );
    if (bytes == null || bytes.isEmpty) {
      throw const HtmlSnapshotException('截图失败：WebView 未返回图像数据');
    }
    return HtmlSnapshot(
      image: bytes,
      mimeType: 'image/jpeg',
      width: width,
      height: height.round(),
      console: log.entries,
      loadTimedOut: timedOut,
    );
  } finally {
    await headless.dispose();
    log.dispose();
  }
}
