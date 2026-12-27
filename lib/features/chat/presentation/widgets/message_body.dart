import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/chat/application/chat_controller.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_state.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_role.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_status.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/blocks/message_block_renderer.dart';
import 'package:aetherlink_flutter/shared/widgets/llm_retry_notice.dart';

/// 一条消息的正文：消息块（或错误文本）、自动重试提示、被截断后的「继续生成」。
///
/// 气泡和简洁两种样式共用，避免新功能只加进其中一种。
class MessageBody extends ConsumerWidget {
  const MessageBody({required this.view, required this.textColor, super.key});

  final ChatMessageView view;
  final Color textColor;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final isUser = view.role == MessageRole.user;
    final isStreaming =
        view.status == MessageStatus.streaming ||
        view.status == MessageStatus.processing;
    final errorText = view.errorText;

    final content =
        view.blocks.isEmpty &&
            view.status == MessageStatus.error &&
            errorText != null
        ? Text(
            errorText,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.error,
            ),
          )
        : MessageBlockRenderer(
            blocks: view.blocks,
            messageStatus: view.status,
            role: view.role,
            textColor: textColor,
          );
    if (isUser) return content;

    if (isStreaming) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          content,
          // 自动重试等待中：「网络中断，N 秒后重试（1/3）」。
          LlmRetryNotice(
            retryKey: view.id,
            margin: const EdgeInsets.only(top: 6),
          ),
        ],
      );
    }

    // Only the last truncated assistant message is eligible for "继续生成".
    final controller = ref.watch(chatControllerProvider.notifier);
    if (controller.truncatedMessageId != view.id) return content;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        content,
        const SizedBox(height: 8),
        _ContinueGeneratingButton(messageId: view.id),
      ],
    );
  }
}

/// A tappable chip shown below a truncated AI reply.
///
/// Mirrors ChatGPT / LibreChat's "Continue generating" UX: when the model's
/// response was cut short by the token limit (`finishReason == 'length'`) and
/// automatic continuation was exhausted, this button lets the user manually
/// trigger another continuation round.
class _ContinueGeneratingButton extends ConsumerWidget {
  const _ContinueGeneratingButton({required this.messageId});

  final String messageId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    return Align(
      alignment: Alignment.centerLeft,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () {
            ref
                .read(chatControllerProvider.notifier)
                .continueGenerating(messageId);
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: theme.colorScheme.primary.withValues(alpha: 0.3),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  LucideIcons.chevronDown,
                  size: 14,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 4),
                Text(
                  '继续生成',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.primary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
