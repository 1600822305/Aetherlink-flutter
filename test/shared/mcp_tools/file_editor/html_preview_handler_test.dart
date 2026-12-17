import 'package:aetherlink_html_preview/aetherlink_html_preview.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/shared/mcp_tools/builtin_tool_catalog.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/file_editor_tools.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/html_preview_handler.dart';

void main() {
  test('preview_html 注册在 file-editor 下，只读免确认', () {
    final def = builtinToolsFor(
      kFileEditorServerName,
    ).where((t) => t.name == 'preview_html').single;
    final props = (def.inputSchema['properties'] as Map<String, Object?>).keys
        .toSet();
    expect(props, containsAll(['path', 'html', 'width', 'full_page']));
    expect(fileEditorNeedsConfirmation('preview_html'), isFalse);
  });

  test('summarizeSnapshotConsole 按级别分组、带重复次数、截断', () {
    final t = DateTime(2026);
    final entries = [
      for (var i = 0; i < 25; i++)
        HtmlConsoleEntry(
          level: HtmlConsoleLevel.error,
          message: 'Uncaught Error: e$i @ ${i + 1}:1',
          time: t,
        ),
      HtmlConsoleEntry(
        level: HtmlConsoleLevel.warning,
        message: 'deprecated',
        time: t,
        count: 3,
      ),
      HtmlConsoleEntry(level: HtmlConsoleLevel.log, message: 'ready', time: t),
    ];
    final r = summarizeSnapshotConsole(entries);
    expect(r['errorCount'], 25);
    expect((r['errors']! as List).length, 20);
    expect(r['warnings'], ['deprecated (×3)']);
    expect(r['logs'], ['ready']);
  });

  test('没有输出时只报 errorCount=0', () {
    expect(summarizeSnapshotConsole(const []), {
      'errorCount': 0,
      'errors': <String>[],
    });
  });
}
