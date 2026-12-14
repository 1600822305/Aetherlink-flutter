import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 起始页显示哪些模块（对应小米浏览器首页右上角的「页面布局」开关）。
class BrowserHomePreferences extends ChangeNotifier {
  static const _kQuickLinksKey = 'browser.home.quickLinks';
  static const _kRecentKey = 'browser.home.recent';

  bool _showQuickLinks = true;
  bool _showRecent = true;

  bool get showQuickLinks => _showQuickLinks;
  bool get showRecent => _showRecent;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _showQuickLinks = prefs.getBool(_kQuickLinksKey) ?? true;
    _showRecent = prefs.getBool(_kRecentKey) ?? true;
    notifyListeners();
  }

  Future<void> setShowQuickLinks(bool value) =>
      _set(_kQuickLinksKey, value, () => _showQuickLinks = value);

  Future<void> setShowRecent(bool value) =>
      _set(_kRecentKey, value, () => _showRecent = value);

  /// 先改内存再落盘：开关要立即生效，保存失败只影响下次启动。
  Future<void> _set(String key, bool value, VoidCallback apply) async {
    apply();
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(key, value);
    } catch (_) {}
  }
}
