import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_chat_request.dart';
import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_message.dart';

/// 明细最多列出的消息条数；超出时只列最大的几条，避免错误报告被撑爆。
const int kRequestSummaryMaxLines = 40;

/// 把一次 LLM 请求压成一段**不含对话原文**的诊断摘要，附在错误报告里。
///
/// 只有条数、角色、字数、图片数、工具调用数和请求开关，所以不会泄露隐私，也
/// 不需要脱敏。目的是下次「某几条消息一重新生成就报错、别的都正常」时，打开
/// 报告就能看出这次请求和成功的有什么不同（哪条特别大、有没有图片或工具回合、
/// 走的哪种协议），而不是只能靠猜。
String summarizeLlmRequest(LlmChatRequest request) {
  final messages = request.messages;
  final systemLength = request.system?.length ?? 0;
  var total = systemLength;
  var images = 0;
  var toolCalls = 0;
  var toolResults = 0;
  final sizes = <int>[];
  for (final m in messages) {
    final length = m.content.length;
    sizes.add(length);
    total += length;
    images += m.images?.length ?? 0;
    toolCalls += m.toolCalls?.length ?? 0;
    if (m.toolCallId != null) toolResults++;
  }

  final b = StringBuffer()
    ..writeln(
      '- 消息 ${messages.length} 条，正文共 $total 字'
      '（system $systemLength 字）',
    )
    ..writeln('- 图片 $images 张，工具调用 $toolCalls 个，工具结果 $toolResults 条')
    ..writeln(
      '- 流式: ${request.stream}，Responses API: ${request.useResponsesAPI}，'
      '工具定义: ${request.tools?.length ?? 0} 个，'
      'max_tokens: ${request.maxTokens ?? '默认'}',
    );

  if (messages.isEmpty) return b.toString().trimRight();

  var largest = 0;
  for (var i = 1; i < sizes.length; i++) {
    if (sizes[i] > sizes[largest]) largest = i;
  }
  b.writeln(
    '- 最大单条: #${largest + 1} ${messages[largest].role.name} '
    '${sizes[largest]} 字',
  );

  // 明细：条数不多时全列；太多就保留最前 / 最后各一半，中间折叠。
  b.writeln('- 明细（序号 角色 字数）:');
  if (messages.length <= kRequestSummaryMaxLines) {
    for (var i = 0; i < messages.length; i++) {
      b.writeln('  ${_line(i, messages[i])}');
    }
  } else {
    final half = kRequestSummaryMaxLines ~/ 2;
    for (var i = 0; i < half; i++) {
      b.writeln('  ${_line(i, messages[i])}');
    }
    b.writeln('  … 省略中间 ${messages.length - half * 2} 条 …');
    for (var i = messages.length - half; i < messages.length; i++) {
      b.writeln('  ${_line(i, messages[i])}');
    }
  }
  return b.toString().trimRight();
}

String _line(int index, LlmMessage m) {
  final flags = <String>[
    if (m.images != null && m.images!.isNotEmpty) '图${m.images!.length}',
    if (m.toolCalls != null && m.toolCalls!.isNotEmpty)
      '调用${m.toolCalls!.length}',
    if (m.toolCallId != null) '工具结果',
  ];
  return '#${index + 1} ${m.role.name} ${m.content.length}'
      '${flags.isEmpty ? '' : ' [${flags.join(' ')}]'}';
}
