import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/features/chat/application/chat_controller.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_state.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_block.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_role.dart';
import 'package:aetherlink_flutter/features/chat/domain/token_estimate.dart';

/// 所有用量标签共用一次计算。关闭用量显示后，无需再遍历历史。
final chatTokenTotalProvider = Provider.autoDispose<int>((ref) {
  final messages = ref.watch(chatControllerProvider).value?.messages;
  if (messages == null) return 0;
  for (final message in messages.reversed) {
    final usage = message.usage;
    if (message.role == MessageRole.assistant && usage != null) {
      return usage.promptTokens + usage.completionTokens;
    }
  }
  var total = 0;
  for (final message in messages) {
    total += _estimate(message);
  }
  return total;
});

int currentMessageTokens(ChatMessageView message) {
  final total = message.usage?.totalTokens ?? 0;
  return total > 0 ? total : _estimate(message);
}

// 流式更新只替换发生变化的消息。用对象身份区分同 ID 的不同正文和注入量。
final _estimates = Expando<int>();

int _estimate(ChatMessageView message) =>
    _estimates[message] ??= _estimateUncached(message);

int _estimateUncached(ChatMessageView message) {
  var tokens = estimateTokens(message.text);
  for (final block in message.blocks) {
    if (block is WorldBookInjectionBlock) tokens += block.estimatedTokens;
  }
  return tokens;
}
