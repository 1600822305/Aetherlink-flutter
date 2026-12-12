import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/app/di/agent_runtime_access.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_event.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/event_stream/tiles/tool_row.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_tool.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/file_editor_support.dart';

void main() {
  test('summarizeMcpToolResult 提取美化 JSON 的错误原因，不再返回孤立的 {', () {
    final err = fileEditorError(
      '用户正在使用此终端，未发送任何输入。请等待用户确认已回到 Shell 提示符，或另选会话。',
    );
    final summary = summarizeMcpToolResult(err);
    expect(summary, startsWith('失败 ✗ 用户正在使用此终端'));
    expect(summary, isNot(contains('{')));

    expect(
      summarizeMcpToolResult(fileEditorOk({'waitingInput': true})),
      '等待输入',
    );
    expect(
      summarizeMcpToolResult(fileEditorOk({'background': true})),
      '已在后台运行',
    );
    expect(summarizeMcpToolResult(fileEditorOk({'exitCode': 0})), '完成');
    expect(summarizeMcpToolResult(fileEditorOk({'exitCode': 2})), '退出码 2');
    expect(
      summarizeMcpToolResult(const McpToolResult('plain output\nsecond line')),
      'plain output',
    );
  });

  testWidgets('ToolRow 对历史遗留的 { 摘要从 resultDetail 兜底还原失败原因', (tester) async {
    final event = ToolCallEvent(
      id: 'e1',
      seq: 1,
      at: DateTime(2026),
      toolName: 'terminal_execute',
      argSummary: 'ls',
      argsDetail: jsonEncode({'command': 'ls'}),
      resultSummary: '失败 ✗ {',
      resultDetail: const JsonEncoder.withIndent(
        '  ',
      ).convert({'success': false, 'error': '用户正在使用此终端，未发送任何输入。'}),
      state: AgentToolCallState.failure,
      elapsed: const Duration(milliseconds: 3),
    );

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: ToolRow(event: event, taskId: 't1'),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.textContaining('用户正在使用此终端'), findsOneWidget);
    expect(find.textContaining('3ms'), findsOneWidget);
    expect(find.text('{ · 3ms'), findsNothing);
  });
}
