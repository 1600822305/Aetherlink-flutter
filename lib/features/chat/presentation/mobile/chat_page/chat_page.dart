import 'package:aetherlink_perf/aetherlink_perf.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/app/di/chat_interface_access.dart';
import 'package:aetherlink_flutter/app/di/sidebar_layout_access.dart';
import 'package:aetherlink_flutter/app/router/app_router.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_controller.dart';
import 'package:aetherlink_flutter/features/chat/application/message_selection_controller.dart';
import 'package:aetherlink_flutter/features/chat/application/sidebar_controllers.dart';
import 'package:aetherlink_flutter/features/chat/presentation/mobile/chat_page/chat_background.dart';
import 'package:aetherlink_flutter/features/chat/presentation/mobile/chat_page/chat_body.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/top_bar/chat_top_bar.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/message_selection_bar.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/sidebar/chat_sidebar.dart';
import 'package:aetherlink_flutter/shared/utils/haptics.dart';
import 'package:aetherlink_flutter/shared/widgets/sidebar_host.dart';

/// The chat home page (mobile). After M4.2.0 stood up the real layout shell and
/// proved the presentation → application → repository → Drift pipeline, M4.2.0b
/// restores the visual chrome 1:1 to the original Aetherlink: a full top bar
/// (menu / topic name / model selector / settings), the integrated input with
/// its button toolbar, the sidebar shell, and a themed background surface.
///
/// It remains a pure view: the message list and title come from
/// application-layer providers ([chatMessagesProvider] / [currentTopicProvider],
/// backed by the M1 [ChatRepository]); an empty database yields an empty list
/// rendered as the empty state — no mock data anywhere. It never imports `data`
/// (Rule 1).
///
/// Nothing is wired this round: sending, streaming, message-block rendering, the
/// model selector, the sidebar's real lists, search and the rest are disabled
/// placeholders (later slices), so the tree keeps its final shape.
class ChatPage extends ConsumerWidget {
  const ChatPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    PerfMonitor.instance.mark(PerfMarker.chatBuild);
    final showSystemPromptBubble = ref.watch(
      chatInterfaceSettingsProvider.select((s) => s.showSystemPromptBubble),
    );
    final background = ref.watch(
      chatInterfaceSettingsProvider.select((s) => s.background),
    );
    // Per-assistant wallpaper overrides the global background (web:
    // 助手壁纸优先级高于全局设置).
    final assistantBackground = ref.watch(
      currentAssistantProvider.select((a) => a?.chatBackground),
    );
    final effectiveBackground = resolveChatBackground(
      assistantBackground,
      background,
    );
    final isSelecting = ref.watch(
      messageSelectionProvider.select((s) => s.isSelecting),
    );

    // Tag the performance monitor with the streaming state so jank during a
    // streaming response is attributed correctly.
    final streamingNow = ref.watch(
      chatControllerProvider.select((s) => s.value?.isStreaming ?? false),
    );
    PerfMonitor.instance.setStreaming(
      streamingNow,
      route: AppRouter.chatPath,
    );

    // resizeToAvoidBottomInset is always false: the keyboard offset is handled
    // manually inside [ChatBody] — matching the original's `position: fixed`
    // input — so the Scaffold body never animates its height during the
    // keyboard transition, eliminating the per-frame ShaderMask re-rasterize
    // that caused visible jank.
    final sidebarLayout = ref.watch(sidebarLayoutStateProvider);
    return PopScope(
      canPop: !isSelecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && isSelecting) {
          ref.read(messageSelectionProvider.notifier).exitSelectionMode();
        }
      },
      child: SidebarHost(
        width: sidebarLayout.width,
        floatingWidth: sidebarLayout.floatingWidth,
        displayMode: sidebarLayout.displayMode,
        dockedCollapsed: sidebarLayout.collapsedOnWide,
        onDockedCollapsedChanged: (v) => setAppSidebarCollapsedOnWide(ref, v),
        onWidthCommit: (w) => commitAppSidebarWidth(ref, w),
        handleBackExit: true,
        drawer: const ChatSidebar(),
        onOpened: Haptics.instance.onSidebar,
        child: Scaffold(
          resizeToAvoidBottomInset: false,
          appBar: isSelecting
              ? const MessageSelectionTopBar()
              : const ChatTopBar(),
          body: ChatBackground(
            background: effectiveBackground,
            child: ChatBody(
              showSystemPromptBubble: showSystemPromptBubble,
              isSelecting: isSelecting,
            ),
          ),
        ),
      ),
    );
  }
}
