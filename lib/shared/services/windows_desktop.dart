import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

typedef WindowsDesktopSettings = ({bool closeToTray, bool launchAtLogin});

abstract final class WindowsDesktop {
  static const _channel = MethodChannel('aetherlink/windows_desktop');

  static bool get isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  static void setSettingsOpener(VoidCallback? open) {
    _channel.setMethodCallHandler(
      open == null
          ? null
          : (call) async {
              if (call.method != 'openSettings') throw MissingPluginException();
              open();
            },
    );
  }

  static Future<void> setActivity({
    required int chats,
    required int agents,
    required int approvals,
  }) async {
    try {
      await _channel.invokeMethod<void>(
        'setActivity',
        Int32List.fromList([chats, agents, approvals]),
      );
    } on MissingPluginException {
      // 支持只热重启 Dart、尚未重新编译 Windows runner 的开发环境。
    } on PlatformException catch (error) {
      debugPrint('更新托盘状态失败：$error');
    }
  }

  static Future<WindowsDesktopSettings> readSettings() =>
      _settings('getSettings');

  static Future<WindowsDesktopSettings> setCloseToTray(bool enabled) =>
      _settings('setCloseToTray', enabled);

  static Future<WindowsDesktopSettings> setLaunchAtLogin(bool enabled) =>
      _settings('setLaunchAtLogin', enabled);

  static Future<WindowsDesktopSettings> _settings(
    String method, [
    bool? value,
  ]) async {
    final settings = await _channel.invokeMapMethod<String, bool>(
      method,
      value,
    );
    if (settings case {
      'closeToTray': final closeToTray,
      'launchAtLogin': final launchAtLogin,
    }) {
      return (closeToTray: closeToTray, launchAtLogin: launchAtLogin);
    }
    throw const FormatException('无法读取 Windows 桌面设置');
  }
}
