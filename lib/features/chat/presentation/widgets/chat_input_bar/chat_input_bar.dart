import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:aetherlink_flutter/app/di/behavior_settings_access.dart';
import 'package:aetherlink_flutter/app/di/input_box_access.dart';
import 'package:aetherlink_flutter/app/di/media_model_access.dart';
import 'package:aetherlink_flutter/app/di/model_access.dart';
import 'package:aetherlink_flutter/app/router/app_router.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_controller.dart';
import 'package:aetherlink_flutter/features/chat/application/composer/composer_attachments_controller.dart';
import 'package:aetherlink_flutter/features/chat/application/input_modes_controller.dart';
import 'package:aetherlink_flutter/features/chat/application/mcp_tools_controller.dart';
import 'package:aetherlink_flutter/features/chat/application/multi_model_mentions_controller.dart';
import 'package:aetherlink_flutter/features/chat/application/composer/long_text_paste.dart';
import 'package:aetherlink_flutter/features/chat/application/sidebar/sidebar_settings_controller.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/chat_input_actions.dart';
import 'package:aetherlink_flutter/features/chat/application/world_book_menu_status.dart';
import 'package:aetherlink_flutter/features/chat/application/parameter_settings_controller.dart';
import 'package:aetherlink_flutter/features/models/domain/current_model.dart';
import 'package:aetherlink_flutter/shared/widgets/app_toast.dart';
import 'package:aetherlink_flutter/shared/widgets/input_box_composer.dart';

import 'package:aetherlink_flutter/features/chat/presentation/widgets/chat_input_bar/input_bar_chips.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/chat_input_bar/media_mode_chip.dart';

const String _noModelHint = '请先配置模型';
const String _connectModelLabel = '去配置';
const String _noMediaModelHint = '请先在 设置 → 辅助模型 → 媒体 配置生成模型';

/// The bottom composer for the chat page: a 1:1 port of the original
/// `IntegratedChatInput`. The visuals live in the shared [InputBoxComposer] so
/// the appearance 输入框管理设置 page previews the exact same widget; this wrapper
/// supplies the chat-specific wiring (the text controller, the send action, and
/// the live input-box configuration from the settings store).
///
/// The send button is wired: it lights up once a current chat model with an API
/// key is configured and the field is non-empty, and a tap hands the text to
/// [ChatController.send]. With no model configured it stays disabled and a tap
/// surfaces the "configure a model first" hint.
///
/// The remaining feature buttons route through a [ChatInputActions]: the 扩展 /
/// 添加内容 buttons open their aggregator menus and 网络搜索 / 图像生成 / 视频生成 toggle
/// their mutually-exclusive session mode; everything else still surfaces
/// 即将支持 until its behavior slice lands.
class ChatInputBar extends ConsumerStatefulWidget {
  const ChatInputBar({super.key});

  /// Inserts text at the composer caret from outside the widget tree — wired
  /// by the mounted composer state, used by the message selection 复制面板's
  /// 引用到输入框 action and HTML 预览的「发给 AI 修复」. Null when no composer
  /// is mounted.
  ///
  /// 聊天输入框和智能体输入框都会注册，可能同时挂着（从聊天页 push 智能体页）。
  /// 用栈而不是单个变量：最后挂载的那个在栈顶；它销毁时只移除自己，下面那个
  /// 自动恢复成目标。单变量的写法在智能体页返回后会把钩子清成 null，聊天页
  /// 输入框明明还在，却只能走「已复制」兜底。
  static void Function(String content)? get insertTextHook =>
      _insertTextHooks.isEmpty ? null : _insertTextHooks.last;

  static final List<void Function(String content)> _insertTextHooks = [];

  /// 挂载输入框时调用；已在栈里则移到栈顶。
  static void registerInsertTextHook(void Function(String content) hook) {
    _insertTextHooks
      ..remove(hook)
      ..add(hook);
  }

  /// 输入框销毁时调用；只移除自己，不影响其它输入框。
  static void unregisterInsertTextHook(void Function(String content) hook) {
    _insertTextHooks.remove(hook);
  }

  @visibleForTesting
  static void debugResetInsertTextHooks() => _insertTextHooks.clear();

  @override
  ConsumerState<ChatInputBar> createState() => _ChatInputBarState();
}

class _ChatInputBarState extends ConsumerState<ChatInputBar> {
  final TextEditingController _controller = TextEditingController();
  late final FocusNode _focusNode = FocusNode(onKeyEvent: _handleKeyEvent);
  bool _hasText = false;

  /// The field text as of the last change, so [_onTextChanged] can diff a step
  /// to spot a pasted run; and a guard so the cleanup write we make when
  /// converting one doesn't re-enter the detector.
  String _lastText = '';
  bool _interceptingPaste = false;

  /// Cached in [build] so the synchronous [_handleKeyEvent] can decide whether a
  /// hardware Enter should fire a send without re-deriving model/stream state.
  bool _canSend = false;

  @override
  void initState() {
    super.initState();
    _lastText = _controller.text;
    _controller.addListener(_onTextChanged);
    ChatInputBar.registerInsertTextHook(_insertPhrase);
  }

  /// Hardware-keyboard Enter handling (port of `useChatInputLogic.handleKeyDown`):
  /// Shift+Enter always inserts a newline; a plain Enter sends when
  /// `sendWithEnter` is on (and, on mobile, 回车换行 isn't forced). When sending
  /// is enabled we always consume the key so no stray newline is inserted, even
  /// if the field can't send yet (empty / no model / streaming) — matching the
  /// original's unconditional `preventDefault`. The mobile soft keyboard is
  /// handled separately via [InputBoxComposer]'s text input action.
  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final isEnter =
        event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter;
    if (!isEnter) return KeyEventResult.ignored;
    if (HardwareKeyboard.instance.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    final behavior = ref.read(appBehaviorSettingsProvider);
    final isMobile =
        defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;
    if (isMobile && behavior.mobileInputMethodEnterAsNewline) {
      return KeyEventResult.ignored;
    }
    if (!behavior.sendWithEnter) return KeyEventResult.ignored;
    if (_canSend) _send();
    return KeyEventResult.handled;
  }

  void _onTextChanged() {
    final hasText = _controller.text.trim().isNotEmpty;
    if (hasText != _hasText) {
      setState(() => _hasText = hasText);
    }
    _maybeInterceptPastedRun();
  }

  /// Catch-all for paste paths that bypass both `PasteTextIntent` and the
  /// context menu (notably the mobile IME clipboard chip, which commits text
  /// straight through the input connection): when 长文本粘贴为文件 is on and a single
  /// edit drops in a run longer than the threshold, pull it back out of the
  /// field and stage it as a file instead.
  ///
  /// On desktop we verify the inserted run matches the system clipboard so a
  /// long programmatic insert is left alone. On mobile the IME clipboard
  /// history commits text directly through the input connection without
  /// updating the system clipboard, so the verification is skipped — the
  /// threshold alone is sufficient (predictive text never inserts that much).
  Future<void> _maybeInterceptPastedRun() async {
    if (_interceptingPaste) return;
    final oldText = _lastText;
    final newText = _controller.text;
    _lastText = newText;

    final settings = ref.read(sidebarSettingsControllerProvider);
    if (!settings.pasteLongTextAsFile) return;
    if (newText.length - oldText.length <= settings.pasteLongTextThreshold) {
      return;
    }
    final insertion = detectInsertion(oldText, newText);
    if (insertion == null ||
        insertion.inserted.length <= settings.pasteLongTextThreshold) {
      return;
    }
    // On desktop, verify the run matches the system clipboard so a long
    // programmatic insert is left alone. On mobile, skip — the IME clipboard
    // history doesn't sync with the system clipboard.
    final isMobile =
        defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;
    if (!isMobile) {
      final clip = await Clipboard.getData(Clipboard.kTextPlain);
      if (clip?.text != insertion.inserted) return;
    }
    final attachment = convertPastedTextToAttachment(
      text: insertion.inserted,
      enabled: settings.pasteLongTextAsFile,
      threshold: settings.pasteLongTextThreshold,
    );
    if (attachment == null || !mounted) return;

    _interceptingPaste = true;
    ref.read(composerAttachmentsProvider.notifier).add(attachment);
    _controller.value = TextEditingValue(
      text: insertion.restored,
      selection: TextSelection.collapsed(offset: insertion.caret),
    );
    _lastText = insertion.restored;
    _interceptingPaste = false;
  }

  @override
  void dispose() {
    ChatInputBar.unregisterInsertTextHook(_insertPhrase);
    _controller.removeListener(_onTextChanged);
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Object? _pending;

  Future<void> _send() async {
    if (_pending != null) return;
    final text = _controller.text;
    final attachments = ref.read(composerAttachmentsProvider);
    if (text.trim().isEmpty && attachments.isEmpty) return;
    final request = Object();
    setState(() => _pending = request);
    _focusNode.unfocus();
    try {
      await ref
          .read(chatControllerProvider.notifier)
          .send(
            text,
            attachments: attachments,
            onAccepted: () {
              if (!mounted || _pending != request) return;
              if (_controller.text == text) _controller.clear();
              final staged = ref.read(composerAttachmentsProvider.notifier);
              for (final attachment in attachments) {
                staged.removeById(attachment.id);
              }
              setState(() => _pending = null);
            },
          );
    } on Object {
      if (mounted) {
        AppToast.error(
          context,
          _pending == request ? '发送失败，已保留输入内容' : '回复处理失败，请重试',
        );
      }
    } finally {
      if (mounted && _pending == request) setState(() => _pending = null);
    }
  }

  /// Paste interceptor (port of `LongTextPasteService.handleTextPaste`): when
  /// 长文本粘贴为文件 is on and the pasted text is longer than the threshold, it is
  /// converted to a pending `.txt` attachment and consumed (returns `true`);
  /// otherwise it falls through to a normal paste.
  Future<bool> _handlePaste(String text) async {
    final settings = ref.read(sidebarSettingsControllerProvider);
    final attachment = convertPastedTextToAttachment(
      text: text,
      enabled: settings.pasteLongTextAsFile,
      threshold: settings.pasteLongTextThreshold,
    );
    if (attachment == null) return false;
    ref.read(composerAttachmentsProvider.notifier).add(attachment);
    return true;
  }

  void _showNoModelHint() {
    final mode = ref.read(inputModeControllerProvider);
    if (mode == InputMode.image || mode == InputMode.video) {
      AppToast.warning(context, _noMediaModelHint);
      return;
    }
    // Taken now: the toast outlives this widget's build and may outlive the
    // widget itself, so its action must not reach for `context` later.
    final router = GoRouter.maybeOf(context);
    AppToast.show(
      context,
      _noModelHint,
      type: AppToastType.warning,
      duration: const Duration(seconds: 5),
      action: AppToastAction(
        label: _connectModelLabel,
        onPressed: () => router?.push(AppRouter.defaultModelPath),
      ),
    );
  }

  /// Sends a tapped 建议 (follow-up suggestion) as a new user message. A no-op
  /// while streaming; sending clears the suggestions via the controller's state
  /// rebuild.
  void _sendSuggestion(String text) {
    if (text.trim().isEmpty) return;
    final isStreaming =
        ref.read(chatControllerProvider).value?.isStreaming ?? false;
    if (isStreaming) return;
    ref.read(chatControllerProvider.notifier).send(text);
  }

  /// Inserts a 快捷短语's content at the caret and leaves the caret just after it
  /// (port of `handleInsertPhrase`). Falls back to appending when the field has
  /// never held a selection.
  void _insertPhrase(String content) {
    final value = _controller.value;
    final text = value.text;
    final selection = value.selection;
    final start = selection.isValid ? selection.start : text.length;
    final end = selection.isValid ? selection.end : text.length;
    final next = text.replaceRange(start, end, content);
    _controller.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: start + content.length),
    );
    _focusNode.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(appInputBoxSettingsProvider);
    final behavior = ref.watch(appBehaviorSettingsProvider);
    // Watched so toggling a session mode rebuilds the toolbar (re-tinting any
    // standalone 网络搜索/图像/视频 button); [ChatInputActions] reads the value lazily.
    ref.watch(inputModeControllerProvider);
    // Watched so arming/disarming 清空内容's confirm repaints the standalone button
    // (确认清空 / red AlertTriangle); the action reads the latch lazily.
    ref.watch(inputClearConfirmProvider);
    // Watched so toggling the MCP 工具 总开关 repaints the standalone MCP button
    // (green when enabled); [ChatInputActions] reads the value lazily. Only the
    // 总开关 matters here, so per-tool toggles don't rebuild the whole bar.
    ref.watch(mcpToolsControllerProvider.select((s) => s.enabled));
    // Watched so changing the reasoning-effort level repaints the standalone
    // 思考程度 button (purple when active); the action reads the value lazily.
    // Only the reasoningEffort value/enabled pair matters here, so edits to
    // other parameters (temperature 等) don't rebuild the whole bar.
    ref.watch(
      parameterSettingsControllerProvider.select(
        (s) => (
          s.getParameterValue('reasoningEffort'),
          s.isParameterEnabled('reasoningEffort'),
        ),
      ),
    );

    final CurrentModel? current = ref.watch(appCurrentModelProvider).value;
    final hasApiKey =
        (current?.model.apiKey?.isNotEmpty ?? false) ||
        (current?.provider.apiKey?.isNotEmpty ?? false);
    // 媒体模式走独立槽位：聊天模型存在与否与能否发无关，反之亦然。
    final inputMode = ref.watch(inputModeControllerProvider);
    final CurrentModel? mediaModel = switch (inputMode) {
      InputMode.image => ref.watch(appMediaImageModelProvider).value,
      InputMode.video => ref.watch(appMediaVideoModelProvider).value,
      InputMode.audio => ref.watch(appMediaAudioModelProvider).value,
      _ => null,
    };
    final mediaReady = mediaModel != null;
    final modelReady =
        inputMode == InputMode.image ||
            inputMode == InputMode.video ||
            inputMode == InputMode.audio
        ? mediaReady
        : current != null && hasApiKey;
    final isStreaming = ref.watch(
      chatControllerProvider.select((a) => a.value?.isStreaming ?? false),
    );
    final attachments = ref.watch(composerAttachmentsProvider);
    // Keeps the 世界书 menu status alive + fresh so ChatInputActions can read it
    // synchronously for the 扩展 menu's 高亮 / 徽标.
    ref.watch(worldBookMenuStatusProvider);
    // 建议模型 follow-up suggestions for the latest reply; tap sends, long-press
    // fills the field. Hidden while streaming (also cleared in state then).
    final suggestions = isStreaming
        ? const <String>[]
        : ref.watch(
            chatControllerProvider.select(
              (a) => a.value?.suggestions ?? const <String>[],
            ),
          );
    // A lone pasted-as-file attachment (no typed text) can still be sent.
    final canSend =
        _pending == null &&
        modelReady &&
        (_hasText || attachments.isNotEmpty) &&
        !isStreaming;
    _canSend = canSend;

    final composer = InputBoxComposer(
      settings: settings,
      controller: _controller,
      focusNode: _focusNode,
      readOnly: _pending != null,
      sendWithEnter: behavior.sendWithEnter,
      enterAsNewline: behavior.mobileInputMethodEnterAsNewline,
      canSend: canSend,
      isStreaming: isStreaming,
      actions: ChatInputActions(ref, insertText: _insertPhrase),
      onPasteText: _handlePaste,
      attachmentsBar: attachments.isEmpty
          ? null
          : ComposerAttachmentChips(
              attachments: attachments,
              onRemove: (id) =>
                  ref.read(composerAttachmentsProvider.notifier).removeById(id),
            ),
      // No model ⇒ a tap surfaces the hint; otherwise the field/streaming state
      // decides whether the send action fires.
      onSend: canSend ? _send : (modelReady ? null : _showNoModelHint),
      onStop: isStreaming
          ? () => ref.read(chatControllerProvider.notifier).stopStreaming()
          : null,
    );

    // Staged 多模型发送 mentions show as chips above the composer; the next send
    // fans out to them. Editable (✕ per chip) and cleared after sending.
    final mentions = ref.watch(multiModelMentionsProvider);
    final mediaChip = (inputMode != null && inputMode != InputMode.webSearch)
        ? MediaModeChip(mode: inputMode)
        : null;

    if (suggestions.isEmpty && mentions.isEmpty && mediaChip == null) {
      return composer;
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (suggestions.isNotEmpty)
          SuggestionBubbles(
            suggestions: suggestions,
            onTap: _sendSuggestion,
            onLongPress: _insertPhrase,
          ),
        if (mentions.isNotEmpty)
          MentionChips(
            mentions: mentions,
            onRemove: (providerId, modelId) => ref
                .read(multiModelMentionsProvider.notifier)
                .remove(providerId, modelId),
            onClear: () =>
                ref.read(multiModelMentionsProvider.notifier).clear(),
          ),
        ?mediaChip,
        composer,
      ],
    );
  }
}

/// The staged 多模型发送 mentions shown above the composer: one chip per chosen
/// model (✕ to drop it), plus a 清空 action. The next send fans the turn out to
/// these models and clears the row.
