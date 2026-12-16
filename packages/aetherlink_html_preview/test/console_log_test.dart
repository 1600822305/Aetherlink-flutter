import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_html_preview/aetherlink_html_preview.dart';

void main() {
  late DateTime now;
  HtmlConsoleLog newLog({int maxEntries = 500}) =>
      HtmlConsoleLog(maxEntries: maxEntries, clock: () => now);

  setUp(() => now = DateTime(2026, 1, 1, 12));

  test('normalizeConsoleError 去掉 Uncaught 前缀与行列号后缀', () {
    expect(
      normalizeConsoleError('Uncaught ReferenceError: x is not defined @ 3:7'),
      'ReferenceError: x is not defined',
    );
    expect(
      normalizeConsoleError('Uncaught (in promise) Error: boom'),
      'Error: boom',
    );
    expect(normalizeConsoleError('  plain  '), 'plain');
  });

  test('连续重复折叠计数，计数计入 errorCount', () {
    final log = newLog();
    log.add(HtmlConsoleLevel.log, 'tick');
    log.add(HtmlConsoleLevel.log, 'tick');
    log.add(HtmlConsoleLevel.error, 'bad');
    log.add(HtmlConsoleLevel.error, 'bad');
    log.add(HtmlConsoleLevel.error, 'bad');
    expect(log.entries.length, 2);
    expect(log.entries.first.count, 2);
    expect(log.errorCount, 3);
    expect(log.warningCount, 0);
  });

  test('同一异常的原生上报与 hook 上报合并，保留带行列号的那条', () {
    final log = newLog();
    log.add(
      HtmlConsoleLevel.error,
      'Uncaught ReferenceError: x is not defined',
    );
    log.add(HtmlConsoleLevel.log, 'between');
    log.add(
      HtmlConsoleLevel.error,
      'Uncaught ReferenceError: x is not defined @ 12:5',
    );
    expect(log.entries.length, 2);
    expect(log.entries.first.message, endsWith('@ 12:5'));
    expect(log.errorCount, 1);
  });

  test('超出去重窗口的同名错误各记一条', () {
    final log = newLog();
    log.add(HtmlConsoleLevel.error, 'Uncaught Error: a');
    log.add(HtmlConsoleLevel.log, 'x');
    now = now.add(const Duration(seconds: 5));
    log.add(HtmlConsoleLevel.error, 'Error: a @ 1:1');
    expect(log.errorCount, 2);
  });

  test('超出 maxEntries 丢弃最早条目', () {
    final log = newLog(maxEntries: 3);
    for (var i = 0; i < 5; i++) {
      log.add(HtmlConsoleLevel.log, 'm$i');
    }
    expect(log.entries.map((e) => e.message), ['m2', 'm3', 'm4']);
    expect(log.droppedCount, 2);
    log.clear();
    expect(log.entries, isEmpty);
    expect(log.droppedCount, 0);
  });

  test('超长消息截断', () {
    final log = HtmlConsoleLog(maxMessageLength: 5, clock: () => now);
    log.add(HtmlConsoleLevel.log, 'abcdefgh');
    expect(log.entries.single.message, 'abcde…');
  });

  test('format 按级别过滤并带重复次数', () {
    final log = newLog();
    log.add(HtmlConsoleLevel.log, 'hello');
    log.add(HtmlConsoleLevel.error, 'boom');
    log.add(HtmlConsoleLevel.error, 'boom');
    expect(log.format(levels: {HtmlConsoleLevel.error}), '[error] boom (×2)');
    expect(log.format(), '[log] hello\n[error] boom (×2)');
  });

  test('变更会通知监听者', () {
    final log = newLog();
    var notified = 0;
    log.addListener(() => notified++);
    log.add(HtmlConsoleLevel.log, 'a');
    log.add(HtmlConsoleLevel.log, 'a');
    log.clear();
    log.clear();
    expect(notified, 3);
  });
}
