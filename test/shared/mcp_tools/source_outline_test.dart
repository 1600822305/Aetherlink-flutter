import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/outline/source_outline.dart';

void main() {
  test('Dart 保留多行签名行号，忽略注释、字符串与方法体内调用', () {
    final symbols = sourceOutline('''// class Fake {}
class A {
  void run({
    int count = 1,
  }) {
    print("} class Other {");
  }
  int get size => 1;
}''', 'Dart');
    expect(symbols.map((s) => (s.name, s.start, s.end, s.depth)), [
      ('A', 2, 9, 0),
      ('run', 3, 7, 1),
      ('size', 8, 8, 1),
    ]);
  });

  test('Python 依据缩进结束方法，忽略文档中的伪声明', () {
    final symbols = sourceOutline(
      'class A:\n    async def go(self):\n        """\n        def fake():\n        """\n        pass\n\ndef end(): pass',
      'Python',
    );
    expect(symbols.map((s) => (s.name, s.end)), [
      ('A', 6),
      ('go', 6),
      ('end', 8),
    ]);
  });

  test('JS、TS、Java、Kotlin 常见声明', () {
    for (final (language, text) in [
      ('JavaScript', 'export const work = async () => {};'),
      ('TypeScript', 'export function work<T>(a: T) { return a; }'),
      ('Java', 'class A { public void work() {} }'),
      ('Kotlin', 'class A { fun work() = 1\n}'),
    ]) {
      expect(sourceOutline(text, language).last.name, 'work', reason: language);
    }
  });
}
