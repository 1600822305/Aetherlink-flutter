import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/shared/mcp_client/process/command_line.dart';

void main() {
  group('splitCommandLine', () {
    test('按空白切分并忽略多余空白', () {
      expect(splitCommandLine('  -y   @scope/server  /root '), [
        '-y',
        '@scope/server',
        '/root',
      ]);
      expect(splitCommandLine('   '), isEmpty);
    });

    test('引号内的空白不切分，反斜杠原样保留', () {
      expect(splitCommandLine(r'--dir "C:\Program Files\x" --name ' "'a b'"), [
        '--dir',
        r'C:\Program Files\x',
        '--name',
        'a b',
      ]);
    });

    test('空引号是一个空参数，引号可与普通字符相连', () {
      expect(splitCommandLine('--flag "" --k="a b"'), ['--flag', '', '--k=a b']);
    });
  });

  test('joinCommandLine 的结果能被 splitCommandLine 还原', () {
    const args = ['-y', r'C:\Program Files\x', '', 'say "hi"', 'plain'];
    expect(splitCommandLine(joinCommandLine(args)), args);
  });

  test('buildPosixCommandLine 转义参数但保留命令本身', () {
    expect(buildPosixCommandLine('npx', ['-y', "it's", 'a b']), r"npx '-y' 'it'\''s' 'a b'");
  });
}