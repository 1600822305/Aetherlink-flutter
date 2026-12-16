import 'dart:io';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Windows 下预览专用的 WebView2 profile。
///
/// 必须与内置浏览器的持久 profile 分开：预览页不能碰到用户在内置浏览器
/// 里的 cookies / 登录态。放在临时目录，进程内首次创建前清空，上一次
/// 预览留下的 localStorage 不会带到下一次运行。其它平台返回 null。
class HtmlPreviewWindowsEnvironment {
  HtmlPreviewWindowsEnvironment._();

  static final instance = HtmlPreviewWindowsEnvironment._();

  Future<WebViewEnvironment?>? _environment;

  Future<WebViewEnvironment?> get() {
    if (!Platform.isWindows) return Future.value(null);
    return _environment ??= _create();
  }

  Future<WebViewEnvironment?> _create() async {
    try {
      final root = await getTemporaryDirectory();
      final profile = Directory(p.join(root.path, 'html_preview', 'webview2'));
      try {
        if (await profile.exists()) await profile.delete(recursive: true);
      } on FileSystemException {
        // 上次进程未退干净时目录可能被占用，沿用即可。
      }
      await profile.create(recursive: true);
      return await WebViewEnvironment.create(
        settings: WebViewEnvironmentSettings(userDataFolder: profile.path),
      );
    } catch (_) {
      // 初始化失败（如未装 WebView2 Runtime）不能毒化后续重试。
      _environment = null;
      rethrow;
    }
  }
}
