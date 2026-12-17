import 'package:freezed_annotation/freezed_annotation.dart';

part 'sidebar_settings.freezed.dart';
part 'sidebar_settings.g.dart';

/// 消息样式 (`settings.messageStyle`, `useSettingsManagement.ts`): `bubble` 气泡
/// 样式（默认）；`plain` 简洁样式。
enum MessageStyle {
  plain('plain', '简洁'),
  bubble('bubble', '气泡');

  const MessageStyle(this.id, this.label);

  /// The original string id persisted in `settings.messageStyle`.
  final String id;

  /// The 设置 tab dropdown label (`messageStyleOptions`).
  final String label;

  static MessageStyle fromId(String? id) {
    for (final v in MessageStyle.values) {
      if (v.id == id) return v;
    }
    return MessageStyle.bubble;
  }
}

/// 侧边栏显示方式（Flutter 特有，无 Web 对应）：`overlay` 覆盖式——抽屉滑入盖在聊天页上
/// 并加遮罩（默认，原生 Material Drawer 行为）；`push` 推开式——抽屉滑入时把聊天页整体向右
/// 推开（参考 kelivo）。内容相同，仅显示方式不同。
enum SidebarDisplayMode {
  overlay('overlay', '覆盖'),
  push('push', '推开');

  const SidebarDisplayMode(this.id, this.label);

  /// 持久化用的字符串 id（同时也是 json_serializable 默认编码的枚举名）。
  final String id;

  /// 设置项下拉的标签。
  final String label;

  static SidebarDisplayMode fromId(String? id) {
    for (final v in SidebarDisplayMode.values) {
      if (v.id == id) return v;
    }
    return SidebarDisplayMode.overlay;
  }
}

/// 设置 tab 布局模式：`compact` 手风琴折叠（默认）；`grouped` 导航进入式（点击分组进入
/// 独立页面，类似助手 tab 的分组交互）。
enum SettingsLayoutMode {
  compact('compact', '折叠'),
  grouped('grouped', '分组');

  const SettingsLayoutMode(this.id, this.label);

  final String id;
  final String label;

  static SettingsLayoutMode fromId(String? id) {
    for (final v in SettingsLayoutMode.values) {
      if (v.id == id) return v;
    }
    return SettingsLayoutMode.compact;
  }
}

/// 对话导航 (`settings.messageNavigation`): `none` 不显示（默认）；`buttons` 显示上下
/// 按钮快速跳转（点击右侧呼吸灯手动呼出，或开启滚动时自动显示）。
/// 历史的 `always` 常驻模式已合并进 `buttons`（旧值自动迁移）。
enum MessageNavigation {
  none('none', '不显示'),
  buttons('buttons', '上下按钮');

  const MessageNavigation(this.id, this.label);

  /// The original string id persisted in `settings.messageNavigation`.
  final String id;

  /// The 设置 tab dropdown label (`messageNavigationOptions`).
  final String label;

  static MessageNavigation fromId(String? id) {
    if (id == 'always') return MessageNavigation.buttons;
    for (final v in MessageNavigation.values) {
      if (v.id == id) return v;
    }
    return MessageNavigation.none;
  }
}

/// The 设置 tab (侧边栏快捷设置面板) configuration the sidebar edits, a port of the
/// fields read by `SettingsTab/index.tsx` + its sub-sections.
///
/// Persisted as a single JSON blob (the Flutter equivalent of the web's
/// `localStorage` `appSettings` + `settings` Redux slice). Defaults mirror the
/// web seeds (`useSettingsStorage` `DEFAULT_SETTINGS` + the `settings` slice
/// `defaults.ts`).
///
/// Scope split (confirmed with the product owner):
///   * 常规设置 7 项 + 侧边栏宽度 are fully wired (see [SidebarSettingsController]
///     consumers); `showMessageDivider` / `copyableCodeBlocks` already drive the
///     chat view, the rest persist and light up as their chat widgets land.
///   * 上下文设置 (`contextCount`, `maxOutputTokens`, `enableMaxOutputTokens`)
///     are wired — `ChatController._contextSettings()` reads them and applies
///     message trimming + `maxTokens` to every `LlmChatRequest`.
///     `contextWindowSize` is informational (displayed in sidebar subtitle).
///   * 输入行为 persists here for its composer slice. 代码块显示 settings are
///     consumed by `CodeBlockView`; Mermaid rendering is still its own slice.
///   * 数学 (单美元) is wired — `AppMarkdown` reads `mathEnableSingleDollar`
///     via Riverpod and passes it to `GptMarkdown.useDollarSignsForLatex`.
///   * 性能节流 / 虚拟化列表 / 代码编辑器主题 / 数学引擎下拉 are Web-only framework tax
///     and are intentionally dropped.
@freezed
abstract class SidebarSettings with _$SidebarSettings {
  const factory SidebarSettings({
    // ── 常规设置 (7 项) ──────────────────────────────────────────────────────
    @Default(true) bool showMessageDivider,
    @Default(true) bool copyableCodeBlocks,
    @Default(true) bool renderUserInputAsMarkdown,
    @Default(true) bool autoScrollToBottom,
    @Default(MessageStyle.bubble) MessageStyle messageStyle,
    // 旧版的 always（常驻显示）已合并进 buttons，未知值回退到 buttons。
    @JsonKey(unknownEnumValue: MessageNavigation.buttons)
    @Default(MessageNavigation.none)
    MessageNavigation messageNavigation,
    // 滚动时显示导航 (`settings.showNavigationOnScroll`)：开启后消息列表滚动时自动
    // 弹出导航面板，停止后自动隐藏。默认关闭，与 Web 一致。
    @Default(false) bool showNavigationOnScroll,
    @Default(true) bool showMessageTokenUsage,
    // 消息正文可选中复制：开启后聊天消息的正文支持长按选中/复制（Flutter
    // SelectionArea）。默认开启。
    @Default(true) bool selectableMessageText,
    // ── 侧边栏宽度 (px) ───────────────────────────────────────────────────────
    // Flutter mobile drawer default 350 (`AppSidebar.solid.tsx`); clamped to
    // [kSidebarWidthMin, getSafeMaxSidebarWidth] when applied.
    @Default(350.0) double sidebarWidth,
    // ── 侧边栏显示方式 (Flutter 特有) ─────────────────────────────────────────
    // overlay 覆盖式（默认，原生抽屉行为）/ push 推开式（聊天页随抽屉右移）。
    @Default(SidebarDisplayMode.overlay) SidebarDisplayMode sidebarDisplayMode,
    // ── 宽屏常驻侧边栏折叠状态 ────────────────────────────────────────────────
    // 平板横屏 / 桌面端（>= 900px）默认展开常驻分栏，用户手动收起后持久化记住。
    @Default(false) bool sidebarCollapsedOnWide,
    // ── 设置 tab 布局模式 ──────────────────────────────────────────────────
    // compact 折叠手风琴（默认）/ grouped 导航进入式。
    @Default(SettingsLayoutMode.compact) SettingsLayoutMode settingsLayoutMode,
    // ── 侧边栏笔记入口 ────────────────────────────────────────────────────
    // 开启后侧边栏新增「笔记」Tab（位于 话题 与 设置 之间）。默认关闭。
    @Default(false) bool showNotesSidebarTab,
    // ── 上下文设置 (已接入 ChatController) ──────────────────────────────────
    @Default(100000) int contextWindowSize,
    @Default(20) int contextCount,
    @Default(8192) int maxOutputTokens,
    @Default(true) bool enableMaxOutputTokens,
    // ── 输入设置 (即将支持) ───────────────────────────────────────────────────
    @Default(false) bool pasteLongTextAsFile,
    @Default(1500) int pasteLongTextThreshold,
    // ── 代码块设置 ─────────────────────────────────────────────────────────
    @Default(true) bool codeShowLineNumbers,
    @Default(true) bool codeCollapsible,
    @Default(true) bool codeWrappable,
    @Default(false) bool codeDefaultCollapsed,
    @Default('auto') String codeHighlightTheme,
    @Default(13) int codeFontSize,
    @Default(false) bool codeFixedHeight,
    @Default(300) int codeMaxHeight,
    @Default(true) bool mermaidEnabled,
    // HTML 代码块显示「预览」入口，在隔离沙箱 WebView 中运行（用户主动点开）。
    @Default(true) bool htmlPreviewEnabled,
    // 助手直接输出、没包代码块的整页 HTML（<!DOCTYPE html> / <html> 开头）自动
    // 按 html 代码块显示。误判（把正文当成 HTML）时用户可在侧边栏关掉，正文
    // 原样按 Markdown 渲染。
    @Default(true) bool htmlDetectBareDocuments,
    // ── 数学公式设置 ─────────────────────────────────────────────────────────
    // Single-dollar inline math; the engine dropdown (KaTeX/MathJax) is dropped
    // because Flutter renders natively with flutter_math_fork.
    @Default(true) bool mathEnableSingleDollar,
  }) = _SidebarSettings;

  factory SidebarSettings.fromJson(Map<String, dynamic> json) =>
      _$SidebarSettingsFromJson(json);
}
