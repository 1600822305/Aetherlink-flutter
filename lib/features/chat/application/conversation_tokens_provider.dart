import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/features/chat/application/chat_controller.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_state.dart';
import 'package:aetherlink_flutter/features/chat/application/send/live_message_snapshot.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_block.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_role.dart';
import 'package:aetherlink_flutter/features/chat/domain/token_estimate.dart';

final _estimates = Expando<int>();
final _historyStats = Expando<({int index, int tokens})>();

int _estimate(ChatMessageView message) => _estimates[message] ??=
    estimateTokens(message.text) +
    message.blocks.whereType<WorldBookInjectionBlock>().fold<int>(
      0,
      (sum, block) => sum + block.estimatedTokens,
    );

int messageTokenCount(ChatMessageView message) {
  final total = message.usage?.totalTokens ?? 0;
  return total > 0 ? total : _estimate(message);
}

// An earlier reply can be regenerated in place. A later assistant's usage
// still takes precedence, even when the active reply has usage of its own.
({int index, int tokens}) _summarize(
  List<ChatMessageView> messages, {
  int skip = -1,
}) {
  for (var i = messages.length - 1; i >= 0; i--) {
    if (i == skip) continue;
    final message = messages[i];
    final usage = message.usage;
    if (message.role == MessageRole.assistant && usage != null) {
      return (index: i, tokens: usage.promptTokens + usage.completionTokens);
    }
  }
  var total = 0;
  for (var i = 0; i < messages.length; i++) {
    if (i != skip) total += _estimate(messages[i]);
  }
  return (index: -1, tokens: total);
}

final conversationTokensProvider = Provider.autoDispose<int>((ref) {
  final messages = ref.watch(chatControllerProvider).value?.messages;
  if (messages == null) return 0;
  if (messages is! LiveMessageSnapshot) return _summarize(messages).tokens;

  final history = messages.history;
  final stats = _historyStats[history] ??= _summarize(
    messages,
    skip: history.index,
  );
  final reply = messages.reply;
  final usage = reply.usage;
  if (stats.index < history.index &&
      reply.role == MessageRole.assistant &&
      usage != null) {
    return usage.promptTokens + usage.completionTokens;
  }
  return stats.index >= 0 ? stats.tokens : stats.tokens + _estimate(reply);
});
