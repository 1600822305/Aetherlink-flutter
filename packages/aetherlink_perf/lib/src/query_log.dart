import 'dart:collection' show ListQueue;
import 'dart:math' as math;

import 'models/perf_models.dart';

/// Totals for one SQL statement.
class QueryStat {
  QueryStat(this.sql);

  final String sql;
  int count = 0;
  double totalMs = 0;
  double maxMs = 0;
  int maxRows = 0;

  /// Runs over [QueryLog.slowMs] that were slow by themselves.
  int slowCount = 0;
  double slowMaxMs = 0;

  /// Runs that were slow because many others were ahead of them.
  int queuedCount = 0;
  double queuedMaxMs = 0;

  /// Most runs seen within one second: many small queries where one would do.
  int burst = 0;
  String burstScene = '';
  String slowScene = '';
  int lastAtUs = 0;

  int _windowStartUs = 0;
  int _windowCount = 0;

  QueryStat snapshot() => QueryStat(sql)
    ..count = count
    ..totalMs = totalMs
    ..maxMs = maxMs
    ..maxRows = maxRows
    ..slowCount = slowCount
    ..slowMaxMs = slowMaxMs
    ..queuedCount = queuedCount
    ..queuedMaxMs = queuedMaxMs
    ..burst = burst
    ..burstScene = burstScene
    ..slowScene = slowScene
    ..lastAtUs = lastAtUs;

  Map<String, dynamic> toJson() => {
    'sql': sql,
    'count': count,
    'totalMs': round1(totalMs),
    'avgMs': round1(count == 0 ? 0 : totalMs / count),
    'maxMs': round1(maxMs),
    'maxRows': maxRows,
    'maxPerSecond': burst,
  };
}

/// A query long enough to be worth lining up with nearby jank.
typedef QueryEvent = ({int startUs, int endUs, int rows, String sql});

/// Database timings as the UI thread sees them, including the wait for the
/// database thread and copying the rows back.
class QueryLog {
  static const double slowMs = 100;

  /// With this many queries already running, a long wait says nothing about the
  /// query itself.
  static const int _queueLength = 5;
  static const double _eventMs = 10;
  static const int _eventCapacity = 500;
  static const int _statCapacity = 400;

  final Map<String, QueryStat> _stats = {};
  final ListQueue<QueryEvent> _events = ListQueue();
  final Map<String, String> _cleaned = {};

  /// Most queries waiting at once when one of them became slow.
  int longestQueue = 0;

  Iterable<QueryStat> get stats => _stats.values;
  Iterable<QueryEvent> get events => _events;

  void clear() {
    _stats.clear();
    _events.clear();
    _cleaned.clear();
    longestQueue = 0;
  }

  void add({
    required String sql,
    required int startUs,
    required int endUs,
    required int rows,
    required String scene,
    int ahead = 0,
  }) {
    final canCache = sql.length <= 1024 && !_sensitive.hasMatch(sql);
    final text = !canCache || _cleaned.length >= 512
        ? cleanSql(sql)
        : _cleaned[sql] ??= cleanSql(sql);
    var stat = _stats[text];
    if (stat == null) {
      if (_stats.length >= _statCapacity) return;
      stat = _stats[text] = QueryStat(text);
    }
    final ms = (endUs - startUs) / 1000;
    stat
      ..count += 1
      ..totalMs += ms
      ..maxRows = math.max(stat.maxRows, rows)
      ..lastAtUs = endUs;
    stat.maxMs = math.max(stat.maxMs, ms);
    if (ms >= slowMs && ahead >= _queueLength) {
      stat
        ..queuedCount += 1
        ..queuedMaxMs = math.max(stat.queuedMaxMs, ms);
      longestQueue = math.max(longestQueue, ahead + 1);
    } else if (ms >= slowMs) {
      stat.slowCount++;
      if (ms > stat.slowMaxMs) {
        stat
          ..slowMaxMs = ms
          ..slowScene = scene;
      }
    }
    if (startUs - stat._windowStartUs > 1000000) {
      stat
        .._windowStartUs = startUs
        .._windowCount = 0;
    }
    stat._windowCount++;
    if (stat._windowCount > stat.burst) {
      stat
        ..burst = stat._windowCount
        ..burstScene = scene;
    }
    if (ms >= _eventMs) {
      _events.addLast((startUs: startUs, endUs: endUs, rows: rows, sql: text));
      if (_events.length > _eventCapacity) _events.removeFirst();
    }
  }

  static final RegExp _space = RegExp(r'\s+');
  static final RegExp _sensitive = RegExp(r'''['"\x60\[]|--|/\*|\d{4}''');
  static final RegExp _tokens = RegExp(
    r'''--[^\r\n]*|/\*[\s\S]*?(?:\*/|$)|'(?:[^']|'')*(?:'|$)'''
    r'''|(?:FROM|JOIN|INTO|UPDATE|TABLE)\s+"[a-z_][a-z0-9_]{0,63}"'''
    r'''|"(?:[^"]|"")*(?:"|$)|\x60[^\x60]*(?:\x60|$)|\[[^\]]*(?:\]|$)'''
    r'''|\b(?:0x[0-9a-f]+|[0-9]+(?:\.[0-9]*)?(?:e[+-]?[0-9]+)?)\b''',
    caseSensitive: false,
  );

  // 只保留固定的媒体类型常量，以及语法上明确为表名的标识符。
  static const _kMediaTypes = {
    "'image'",
    "'text'",
    "'audio'",
    "'video'",
    "'file'",
  };

  static String _redact(Match match) {
    final token = match[0]!;
    if (token.startsWith('--') || token.startsWith('/*')) return ' ';
    if (token.startsWith("'")) {
      return _kMediaTypes.contains(token) ? token : "'…'";
    }
    if (token.startsWith('"') ||
        token.startsWith('\x60') ||
        token.startsWith('[')) {
      return '"…"';
    }
    if (token.contains('"')) return token;
    if (match.start > 0 && match.input[match.start - 1] == '?') return '';
    return '?';
  }

  static final RegExp _params = RegExp(r'\?\d*(?:\s*,\s*\?\d*)+');

  /// Shortens [sql] and drops anything that could be user content: bound values
  /// are never passed in, but a statement may still have text written into it.
  static String cleanSql(String sql) {
    final prefix = sql.length > 4096 ? sql.substring(0, 4096) : sql;
    final text = prefix
        .replaceAllMapped(_tokens, _redact)
        .replaceAll(_space, ' ')
        .replaceAll(_params, '?…')
        .trim();
    return text.length <= 240 ? text : '${text.substring(0, 240)}…';
  }
}
