import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'package:aetherlink_flutter/app/di/json_kv_notifier.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_providers.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/sidebar_settings.dart';
import 'package:aetherlink_flutter/features/chat/domain/repositories/chat_repository.dart';

export 'package:aetherlink_flutter/shared/widgets/sidebar_host.dart'
    show
        isWideSidebarLayout,
        kSidebarMobileBreakpoint,
        kSidebarMobileMax,
        kSidebarViewportSafeMargin,
        kSidebarWidthMax,
        kSidebarWidthMin,
        kSidebarWidthPresets,
        safeMaxSidebarWidth;

part 'sidebar_settings_controller.g.dart';

/// Storage key for the persisted 侧边栏设置 (a single JSON blob, the Flutter
/// equivalent of the web's `localStorage` `appSettings` + `settings` slice).
const String kSidebarSettingsKey = 'sidebarSettings';

/// Holds the 设置 tab (侧边栏快捷设置面板) configuration so the sidebar stays a pure
/// view and the chat view can react to the wired-up toggles.
///
/// `keepAlive: true`: an app-level preference shared by the sidebar, the drawer
/// width and the chat view. Hydrated from the Drift key/value store on first
/// build and written through on every change (the port of the web
/// `dexieStorage.saveSetting` / `localStorage` `appSettings`), so it survives a
/// full restart.
@Riverpod(keepAlive: true)
class SidebarSettingsController extends _$SidebarSettingsController
    with JsonKvNotifier<SidebarSettings> {
  @override
  ChatRepository get kvStore => ref.read(chatRepositoryProvider);

  @override
  String get storageKey => kSidebarSettingsKey;

  @override
  SidebarSettings fromStored(Map<String, dynamic> json) =>
      SidebarSettings.fromJson(json);

  @override
  Map<String, dynamic> toStored(SidebarSettings value) => value.toJson();

  @override
  SidebarSettings build() => hydrate(const SidebarSettings());

  // ── 常规设置 ────────────────────────────────────────────────────────────
  /// Toggles 消息分割线 (wired: [_MessageListView] draws a divider between bubbles).
  void setShowMessageDivider(bool value) =>
      persist(state.copyWith(showMessageDivider: value));

  /// Toggles 代码块可复制 (wired: [CodeBlockView] hides its copy button when off).
  void setCopyableCodeBlocks(bool value) =>
      persist(state.copyWith(copyableCodeBlocks: value));

  /// Toggles 渲染用户输入 (wired: [MainTextBlockView] falls back to plain
  /// selectable text for user messages when off).
  void setRenderUserInputAsMarkdown(bool value) =>
      persist(state.copyWith(renderUserInputAsMarkdown: value));

  /// Toggles 自动下滑 (persisted; chat-view effect 即将支持).
  void setAutoScrollToBottom(bool value) =>
      persist(state.copyWith(autoScrollToBottom: value));

  /// Sets 消息样式 (persisted; chat-view effect 即将支持).
  void setMessageStyle(MessageStyle value) =>
      persist(state.copyWith(messageStyle: value));

  /// Sets 对话导航 (wired: [ChatNavigationOverlay] shows the jump panel).
  void setMessageNavigation(MessageNavigation value) =>
      persist(state.copyWith(messageNavigation: value));

  /// Toggles 滚动时显示导航 (wired: [ChatNavigationOverlay] pops the jump panel
  /// while the message list scrolls).
  void setShowNavigationOnScroll(bool value) =>
      persist(state.copyWith(showNavigationOnScroll: value));

  /// Toggles 显示Token用量 (wired: [MessageToolbar] hides its [TokenDisplay]
  /// chip when off).
  void setShowMessageTokenUsage(bool value) =>
      persist(state.copyWith(showMessageTokenUsage: value));

  /// Toggles 消息可复制 (wired: [MainTextBlockView] wraps the rendered body in a
  /// [SelectionArea] so the text can be long-press selected/copied).
  void setSelectableMessageText(bool value) =>
      persist(state.copyWith(selectableMessageText: value));

  // ── 侧边栏宽度 ──────────────────────────────────────────────────────────
  /// Live-previews 侧边栏宽度 without persisting — the dialog drives this on every
  /// drag so the drawer resizes in real time, then commits with [setSidebarWidth]
  /// on 保存 or reverts to the original value on 取消 (mirrors `SidebarWidthDialog`).
  void previewSidebarWidth(double value) =>
      state = state.copyWith(sidebarWidth: value);

  /// Commits 侧边栏宽度; the value is clamped against the live screen width by the
  /// dialog before it reaches here.
  void setSidebarWidth(double value) =>
      persist(state.copyWith(sidebarWidth: value));

  // ── 侧边栏显示方式 ──────────────────────────────────────────────────────
  /// Sets 侧边栏显示方式 (wired: [SidebarHost] switches between overlay/push).
  void setSidebarDisplayMode(SidebarDisplayMode value) =>
      persist(state.copyWith(sidebarDisplayMode: value));

  /// Persists the wide-screen docked collapsed state (tablet/desktop).
  void setSidebarCollapsedOnWide(bool value) =>
      persist(state.copyWith(sidebarCollapsedOnWide: value));

  // ── 上下文设置 (已接入 ChatController) ──────────────────────────────────
  void setContextWindowSize(int value) =>
      persist(state.copyWith(contextWindowSize: value));

  void setContextCount(int value) =>
      persist(state.copyWith(contextCount: value));

  void setMaxOutputTokens(int value) =>
      persist(state.copyWith(maxOutputTokens: value));

  void setEnableMaxOutputTokens(bool value) =>
      persist(state.copyWith(enableMaxOutputTokens: value));

  // ── 输入设置 (即将支持) ───────────────────────────────────────────────────
  void setPasteLongTextAsFile(bool value) =>
      persist(state.copyWith(pasteLongTextAsFile: value));

  void setPasteLongTextThreshold(int value) =>
      persist(state.copyWith(pasteLongTextThreshold: value));

  // ── 代码块设置 ─────────────────────────────────────────────────────────
  void setCodeShowLineNumbers(bool value) =>
      persist(state.copyWith(codeShowLineNumbers: value));

  void setCodeCollapsible(bool value) =>
      persist(state.copyWith(codeCollapsible: value));

  void setCodeWrappable(bool value) =>
      persist(state.copyWith(codeWrappable: value));

  void setCodeDefaultCollapsed(bool value) =>
      persist(state.copyWith(codeDefaultCollapsed: value));

  void setCodeHighlightTheme(String value) =>
      persist(state.copyWith(codeHighlightTheme: value));

  void setCodeFontSize(int value) =>
      persist(state.copyWith(codeFontSize: value.clamp(10, 24)));

  void setCodeFixedHeight(bool value) =>
      persist(state.copyWith(codeFixedHeight: value));

  void setCodeMaxHeight(int value) =>
      persist(state.copyWith(codeMaxHeight: value.clamp(100, 800)));

  void setMermaidEnabled(bool value) =>
      persist(state.copyWith(mermaidEnabled: value));

  void setHtmlPreviewEnabled(bool value) =>
      persist(state.copyWith(htmlPreviewEnabled: value));

  void setHtmlDetectBareDocuments(bool value) =>
      persist(state.copyWith(htmlDetectBareDocuments: value));

  // ── 设置 tab 布局模式 ─────────────────────────────────────────────────────
  void setSettingsLayoutMode(SettingsLayoutMode value) =>
      persist(state.copyWith(settingsLayoutMode: value));

  // ── 侧边栏笔记入口 ────────────────────────────────────────────────────────
  /// Toggles the sidebar 笔记 Tab (wired: [ChatSidebar] adds/removes the tab).
  void setShowNotesSidebarTab(bool value) =>
      persist(state.copyWith(showNotesSidebarTab: value));

  // ── 数学公式设置 ─────────────────────────────────────────────────────────
  void setMathEnableSingleDollar(bool value) =>
      persist(state.copyWith(mathEnableSingleDollar: value));
}
