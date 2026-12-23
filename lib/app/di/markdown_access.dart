/// App-level composition seam（智能体架构稿 §决策记录 13：agent 与 chat
/// 互不引用）：智能体事件流的助手叙述要复用聊天页同一套 Markdown 渲染
/// （定稿 [AppMarkdown] / 流式 [StreamingMarkdownBody]），经由这里取，
/// agent 侧不直接 import features/chat。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:aetherlink_flutter/features/chat/application/sidebar/sidebar_settings_controller.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/blocks/html_preview/html_preview_page.dart';

export 'package:aetherlink_flutter/features/chat/presentation/widgets/blocks/app_markdown.dart'
    show AppMarkdown;
export 'package:aetherlink_flutter/features/chat/presentation/widgets/blocks/code_block/code_block_view.dart'
    show htmlFilePreviewRoute;
export 'package:aetherlink_flutter/features/chat/presentation/widgets/blocks/html_preview/bare_html_fence.dart'
    show fenceBareHtmlDocuments;
export 'package:aetherlink_flutter/features/chat/presentation/widgets/blocks/html_preview/html_preview_page.dart'
    show isHtmlPreviewable;
export 'package:aetherlink_flutter/features/chat/presentation/widgets/blocks/markdown_body.dart'
    show StreamingMarkdownBody;

final htmlFilePreviewEnabledProvider = Provider<bool>(
  (ref) =>
      isHtmlPreviewPlatformSupported &&
      ref.watch(
        sidebarSettingsControllerProvider.select((s) => s.htmlPreviewEnabled),
      ),
);

final detectBareHtmlProvider = Provider<bool>(
  (ref) => ref.watch(
    sidebarSettingsControllerProvider.select((s) => s.htmlDetectBareDocuments),
  ),
);
