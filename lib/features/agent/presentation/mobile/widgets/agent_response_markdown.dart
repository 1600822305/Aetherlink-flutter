import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/app/di/markdown_access.dart';
import 'package:aetherlink_flutter/app/di/message_selection_access.dart';

class AgentResponseMarkdown extends ConsumerWidget {
  const AgentResponseMarkdown({
    required this.content,
    required this.style,
    this.isStreaming = false,
    super.key,
  });

  final String content;
  final TextStyle? style;
  final bool isStreaming;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final markdown = ref.watch(detectBareHtmlProvider)
        ? fenceBareHtmlDocuments(content, isStreaming: isStreaming)
        : content;
    if (isStreaming) {
      // 光标不能成为源码的一部分，也不能紧跟在闭合围栏后阻止预览。
      return StreamingMarkdownBody(
        content: markdown.contains('```') ? markdown : '$markdown▍',
        style: style,
      );
    }
    return SettingAwareMessageSelectionArea(
      child: AppMarkdown(content: markdown, style: style),
    );
  }
}
