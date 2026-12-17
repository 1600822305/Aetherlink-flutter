import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/chat/application/send/request_summary.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/chat_error.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_role.dart';
import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_chat_request.dart';
import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_content_image.dart';
import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_message.dart';
import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_tool_call.dart';
import 'package:aetherlink_flutter/shared/domain/model.dart';

const _model = Model(id: 'm', name: 'm', provider: 'p');

LlmChatRequest _request(List<LlmMessage> messages, {String? system}) =>
    LlmChatRequest(model: _model, messages: messages, system: system);

void main() {
  group('summarizeLlmRequest', () {
    test('统计条数 / 字数 / 最大单条，且不含对话原文', () {
      const secret = 'TOP-SECRET-CONTENT';
      final s = summarizeLlmRequest(
        _request([
          const LlmMessage(role: MessageRole.user, content: 'hi'),
          LlmMessage(role: MessageRole.assistant, content: 'a' * 50),
          LlmMessage(role: MessageRole.user, content: '$secret${'x' * 100}'),
        ], system: 'sys'),
      );
      expect(s, contains('消息 3 条'));
      expect(s, contains('正文共 ${2 + 50 + secret.length + 100 + 3} 字'));
      expect(s, contains('system 3 字'));
      expect(s, contains('最大单条: #3 user ${secret.length + 100} 字'));
      expect(s, contains('#1 user 2'));
      expect(s, contains('#2 assistant 50'));
      expect(s, isNot(contains(secret)));
    });

    test('图片与工具回合在明细里带标记', () {
      final s = summarizeLlmRequest(
        _request([
          const LlmMessage(
            role: MessageRole.user,
            content: 'look',
            images: [LlmContentImage(mimeType: 'image/png', base64Data: 'AA')],
          ),
          const LlmMessage(
            role: MessageRole.assistant,
            content: '',
            toolCalls: [LlmToolCall(id: '1', name: 'f', arguments: '{}')],
          ),
          const LlmMessage(
            role: MessageRole.user,
            content: 'res',
            toolCallId: '1',
            toolName: 'f',
          ),
        ]),
      );
      expect(s, contains('图片 1 张，工具调用 1 个，工具结果 1 条'));
      expect(s, contains('#1 user 4 [图1]'));
      expect(s, contains('#2 assistant 0 [调用1]'));
      expect(s, contains('#3 user 3 [工具结果]'));
    });

    test('消息过多时折叠中间，保留首尾', () {
      final messages = [
        for (var i = 0; i < 100; i++)
          LlmMessage(role: MessageRole.user, content: 'x' * (i + 1)),
      ];
      final s = summarizeLlmRequest(_request(messages));
      expect(s, contains('消息 100 条'));
      expect(s, contains('#1 user 1'));
      expect(s, contains('#100 user 100'));
      expect(s, contains('省略中间 ${100 - kRequestSummaryMaxLines} 条'));
      expect(s, isNot(contains('#50 user')));
    });

    test('没有消息时不抛异常', () {
      final s = summarizeLlmRequest(_request(const []));
      expect(s, contains('消息 0 条'));
      expect(s, isNot(contains('最大单条')));
    });
  });

  group('ChatError.toReport 请求摘要', () {
    ChatError error({String? summary}) => ChatError(
      phase: ChatErrorPhase.request,
      type: 'NetworkFailure',
      message: 'boom',
      occurredAt: DateTime(2026, 12, 17),
      requestSummary: summary,
    );

    test('有摘要时写入独立小节', () {
      final report = error(summary: '- 消息 3 条').toReport();
      expect(report, contains('### 请求摘要（不含对话原文）'));
      expect(report, contains('- 消息 3 条'));
    });

    test('没有摘要时不出现该小节；旧数据 JSON 仍能解析', () {
      expect(error().toReport(), isNot(contains('请求摘要')));
      final json = error().toJson()..remove('requestSummary');
      expect(ChatError.fromJson(json).requestSummary, isNull);
    });

    test('摘要随 JSON 往返保留', () {
      final restored = ChatError.fromJson(error(summary: 'S').toJson());
      expect(restored.requestSummary, 'S');
    });
  });
}
