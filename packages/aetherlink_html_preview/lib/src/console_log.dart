import 'package:flutter/foundation.dart';

enum HtmlConsoleLevel { debug, log, info, warning, error }

@immutable
class HtmlConsoleEntry {
  const HtmlConsoleEntry({
    required this.level,
    required this.message,
    required this.time,
    this.count = 1,
  });

  final HtmlConsoleLevel level;
  final String message;
  final DateTime time;

  /// 连续重复的同一条消息折叠成一条，记次数（类似 DevTools 的 ×N）。
  final int count;

  HtmlConsoleEntry copyWith({String? message, int? count}) => HtmlConsoleEntry(
    level: level,
    message: message ?? this.message,
    time: time,
    count: count ?? this.count,
  );
}

final RegExp _uncaughtPrefix = RegExp(r'^Uncaught\s+(\(in promise\)\s+)?');
final RegExp _locationSuffix = RegExp(r'\s+@\s+\d+:\d+$');

/// 去掉 `Uncaught ` 前缀与 ` @ 行:列` 后缀，用于判断两条错误是否同一个。
String normalizeConsoleError(String message) => message
    .trim()
    .replaceFirst(_uncaughtPrefix, '')
    .replaceFirst(_locationSuffix, '')
    .trim();

/// 预览页控制台日志：折叠连续重复、合并同一异常的双重上报、限制条数。
class HtmlConsoleLog extends ChangeNotifier {
  HtmlConsoleLog({
    this.maxEntries = 500,
    this.maxMessageLength = 4000,
    this.dedupeWindow = const Duration(seconds: 1),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final int maxEntries;
  final int maxMessageLength;
  final Duration dedupeWindow;
  final DateTime Function() _clock;

  final List<HtmlConsoleEntry> _entries = [];
  int _dropped = 0;

  List<HtmlConsoleEntry> get entries => List.unmodifiable(_entries);

  /// 因超出 [maxEntries] 被丢弃的最早条目数。
  int get droppedCount => _dropped;

  int get errorCount => _countOf(HtmlConsoleLevel.error);
  int get warningCount => _countOf(HtmlConsoleLevel.warning);

  int _countOf(HtmlConsoleLevel level) => _entries
      .where((e) => e.level == level)
      .fold(0, (sum, e) => sum + e.count);

  void add(HtmlConsoleLevel level, String message) {
    final now = _clock();
    var text = message;
    if (text.length > maxMessageLength) {
      text = '${text.substring(0, maxMessageLength)}…';
    }

    if (_entries.isNotEmpty) {
      final last = _entries.last;
      if (last.level == level && last.message == text) {
        _entries[_entries.length - 1] = last.copyWith(count: last.count + 1);
        notifyListeners();
        return;
      }
    }

    if (level == HtmlConsoleLevel.error && _mergeDuplicateError(text, now)) {
      notifyListeners();
      return;
    }

    _entries.add(HtmlConsoleEntry(level: level, message: text, time: now));
    if (_entries.length > maxEntries) {
      _entries.removeAt(0);
      _dropped++;
    }
    notifyListeners();
  }

  /// 同一个未捕获异常可能被 WebView 原生上报和注入的 error hook 各报一次：
  /// 窗口期内归一化后相同就合并，保留带行列号的那条。
  bool _mergeDuplicateError(String text, DateTime now) {
    final core = normalizeConsoleError(text);
    final hasLocation = _locationSuffix.hasMatch(text.trim());
    for (var i = _entries.length - 1; i >= 0 && i >= _entries.length - 5; i--) {
      final e = _entries[i];
      if (now.difference(e.time) > dedupeWindow) break;
      if (e.level != HtmlConsoleLevel.error) continue;
      if (normalizeConsoleError(e.message) != core) continue;
      if (hasLocation && !_locationSuffix.hasMatch(e.message.trim())) {
        _entries[i] = e.copyWith(message: text);
      }
      return true;
    }
    return false;
  }

  void clear() {
    if (_entries.isEmpty && _dropped == 0) return;
    _entries.clear();
    _dropped = 0;
    notifyListeners();
  }

  /// 纯文本导出（复制 / 发给 AI）。
  String format({Set<HtmlConsoleLevel>? levels}) {
    final buf = StringBuffer();
    for (final e in _entries) {
      if (levels != null && !levels.contains(e.level)) continue;
      buf.write('[${e.level.name}] ${e.message}');
      if (e.count > 1) buf.write(' (×${e.count})');
      buf.writeln();
    }
    return buf.toString().trimRight();
  }
}
