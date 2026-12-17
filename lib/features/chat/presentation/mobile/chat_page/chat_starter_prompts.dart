import 'package:flutter/material.dart';

import 'package:aetherlink_flutter/features/chat/presentation/widgets/chat_input_bar/chat_input_bar.dart';

/// A few concrete things to ask, shown under the empty-conversation notice.
/// Tapping one puts its text into the composer for the user to edit — it is
/// never sent on its own.
class ChatStarterPrompts extends StatelessWidget {
  const ChatStarterPrompts({super.key});

  static const String _heading = '试试这些，点一条会先放进输入框';

  /// (category, text placed in the composer).
  static const List<(String, String)> _prompts = [
    ('改写', '帮我把这段话改得更礼貌：'),
    ('解释', '用三句话解释什么是 MCP，并举一个生活里的例子。'),
    ('整理', '把下面的会议记录整理成待办清单，写明负责人和日期：\n'),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.color;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 500),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(_heading, style: theme.textTheme.bodySmall),
            const SizedBox(height: 4),
            for (final (label, text) in _prompts) ...[
              const Divider(height: 1),
              InkWell(
                onTap: () => ChatInputBar.insertTextHook?.call(text),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 36,
                        child: Text(
                          label,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: muted,
                          ),
                        ),
                      ),
                      Expanded(
                        child: Text(
                          text.trim(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
            const Divider(height: 1),
          ],
        ),
      ),
    );
  }
}
