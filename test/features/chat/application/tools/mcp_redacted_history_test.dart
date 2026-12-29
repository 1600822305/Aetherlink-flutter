import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/chat/application/chat_state.dart';
import 'package:aetherlink_flutter/features/chat/application/mcp_tools_controller.dart';
import 'package:aetherlink_flutter/features/chat/application/send/llm_history_builder.dart';
import 'package:aetherlink_flutter/features/chat/data/datasources/local/model_converters.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_block.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_block_status.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_role.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_status.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/mcp_prompt.dart';

void main() {
  const args = {
    'action': 'call',
    'tool': 'manage_mcp',
    'server': '@aether/settings',
    'arguments': {
      'action': 'add',
      'config': {
        'headers': {'X-Custom': 'old-value'},
        'args': ['--token', 'old-value'],
      },
    },
  };

  for (final mode in McpMode.values) {
    test('旧聊天记录在 $mode 模式重放时隐藏 Bridge 内的凭据', () {
      final builder = LlmHistoryBuilder(() => throw StateError('意外依赖'));
      final view = ChatMessageView(
        id: 'msg',
        role: MessageRole.assistant,
        status: MessageStatus.success,
        blocks: [
          MessageBlock.tool(
            id: 'block',
            messageId: 'msg',
            status: MessageBlockStatus.success,
            createdAt: DateTime(2026),
            toolId: 'id',
            toolName: 'mcp_bridge',
            arguments: args,
          ),
        ],
      );
      final messages = builder.toolHistoryMessages(view, fallbackMode: mode);
      const converter = MessageBlockConverter();
      final stored = converter.toSql(view.blocks.single);
      expect(stored, contains('old-value'));
      final visible = converter.fromSql(stored) as ToolBlock;
      expect(visible.arguments.toString(), isNot(contains('old-value')));
      expect(visible.arguments.toString(), contains('X-Custom'));
      final assistant = messages.first;
      final output = mode == McpMode.prompt
          ? assistant.content
          : assistant.toolCalls!.single.arguments;
      expect(output, contains('X-Custom'));
      expect(output, isNot(contains('old-value')));
      expect(output, contains('manage_mcp'));
    });
  }

  test('提示词注入模式流式展示和回填都隐藏配置，保留正文', () {
    const partial =
        '说明<tool_use><name>manage_mcp</name><arguments>{"config":{"env":{"CUSTOM":"old-value';
    expect(removeToolUseTags(partial), '说明');
    final rendered = formatToolUse('mcp_bridge', args);
    expect(rendered, isNot(contains('old-value')));
    expect(removeToolUseTags('说明$rendered结尾'), '说明结尾');
  });
}
