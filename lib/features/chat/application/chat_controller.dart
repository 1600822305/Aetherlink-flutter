import 'dart:async';
import 'dart:convert';

import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'package:aetherlink_flutter/app/di/knowledge_access.dart';
import 'package:aetherlink_flutter/app/di/memory_access.dart';
import 'package:aetherlink_flutter/app/di/media_model_access.dart';
import 'package:aetherlink_flutter/app/di/model_access.dart';
import 'package:aetherlink_flutter/core/utils/id_generator.dart';
import 'package:aetherlink_flutter/features/chat/application/combo_executor.dart';
import 'package:aetherlink_flutter/app/di/model_combo_access.dart';
import 'package:aetherlink_flutter/app/di/world_book_access.dart'
    show WorldBookTrigger;
import 'package:aetherlink_flutter/features/chat/application/input_modes_controller.dart';
import 'package:aetherlink_flutter/features/chat/application/streaming_registry.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_block_status.dart';
import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_cancel_token.dart';
import 'package:aetherlink_flutter/shared/domain/model_combo.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_providers.dart';
import 'package:aetherlink_flutter/features/chat/application/parameter_settings_controller.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_send_hooks.dart';
import 'package:aetherlink_flutter/features/chat/application/send/interrupted_settlement.dart'
    as send_svc;
import 'package:aetherlink_flutter/features/chat/application/send/llm_history_builder.dart';
import 'package:aetherlink_flutter/features/chat/application/send/chat_error_capture.dart';
import 'package:aetherlink_flutter/features/chat/application/send/llm_request_params.dart';
import 'package:aetherlink_flutter/features/chat/application/send/message_view_projector.dart';
import 'package:aetherlink_flutter/features/chat/application/send/system_prompt_builder.dart';
import 'package:aetherlink_flutter/features/chat/application/modes/chat_mode_context.dart';
import 'package:aetherlink_flutter/features/chat/application/modes/debate_send_service.dart';
import 'package:aetherlink_flutter/features/chat/application/modes/media_generation_send_service.dart';
import 'package:aetherlink_flutter/features/chat/application/modes/multi_model_send_service.dart';
import 'package:aetherlink_flutter/features/chat/application/modes/translate_send_service.dart';
import 'package:aetherlink_flutter/features/chat/application/send/turn_finisher.dart';
import 'package:aetherlink_flutter/features/chat/application/send/turn_stream_binder.dart';
import 'package:aetherlink_flutter/features/chat/application/send/world_book_request_builder.dart';
import 'package:aetherlink_flutter/features/world_book/domain/world_book_turn.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_state.dart';
import 'package:aetherlink_flutter/features/chat/application/message_versioning.dart';
import 'package:aetherlink_flutter/features/chat/application/mcp_tools_controller.dart';
import 'package:aetherlink_flutter/features/chat/application/mounted_knowledge_bases_controller.dart';
import 'package:aetherlink_flutter/features/chat/application/multi_model_mentions_controller.dart';
import 'package:aetherlink_flutter/features/chat/application/sidebar_controllers.dart';
import 'package:aetherlink_flutter/features/chat/application/sidebar/sidebar_settings_controller.dart';
import 'package:aetherlink_flutter/features/chat/application/tools/tool_executor.dart';
import 'package:aetherlink_flutter/features/chat/application/tools/tool_routes.dart';
import 'package:aetherlink_flutter/features/chat/application/tools/tool_setup.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/composer_attachment.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message.dart';
import 'package:aetherlink_flutter/features/chat/domain/message_ordering.dart';
import 'package:aetherlink_flutter/shared/domain/model_detection/model_checks.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_block.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_file_reference.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_role.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_status.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/chat_error.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/multi_model_message_style.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/metrics.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/usage.dart';
import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_chat_request.dart';
import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_message.dart';
import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_stream_chunk.dart';
import 'package:aetherlink_flutter/features/chat/domain/repositories/chat_repository.dart';
import 'package:aetherlink_flutter/features/chat/domain/translate/translate_language.dart';
import 'package:aetherlink_flutter/features/models/domain/current_model.dart';
import 'package:aetherlink_flutter/shared/domain/assistant_regex.dart';
import 'package:aetherlink_flutter/shared/domain/model.dart';
import 'package:aetherlink_flutter/shared/domain/model_provider.dart';
import 'package:aetherlink_flutter/shared/domain/topic.dart';
import 'package:aetherlink_flutter/shared/services/mobile_background.dart'
    show BackgroundTaskOutcome;

part 'chat_controller.g.dart';

/// Orchestrates the chat send/stream loop (application layer).
///
/// It owns the rendered conversation ([ChatState]) and depends only on ports:
/// the [ChatRepository] for persistence, the cross-feature current model
/// (`appCurrentModelProvider`), and the `LlmGatewayFactory` for the gateway —
/// every concrete implementation is injected via Riverpod (the DI seam in
/// `chat_providers.dart` / `app/di/model_access.dart`), so the boundary tests
/// hold and tests run the whole loop with a fake gateway.
///
/// Send flow: persist the user message (+ `main_text` block) → persist a
/// streaming assistant message → build an [LlmChatRequest] from the current
/// model + history → subscribe to the gateway stream, accumulating text into
/// the assistant's `main_text` and reasoning into its `thinking` while updating
/// state per chunk → on [LlmDone] finalize and persist the blocks; on a stream
/// error mark the message errored and persist an `error` block.
@riverpod
class ChatController extends _$ChatController {
  static const String _defaultAssistantId = 'default-assistant';

  String? _topicId;
  String _assistantId = _defaultAssistantId;

  /// The id of the last assistant message that was truncated due to
  /// `finishReason == 'length'` after exhausting auto-continues. Cleared on
  /// the next send / regenerate. The UI reads this to show a "继续生成" button.
  String? _truncatedMessageId;

  ChatRepository get _repo => ref.read(chatRepositoryProvider);

  /// Message version history operations (manual save / switch / delete /
  /// regenerate-time archival), extracted to [MessageVersioning].
  MessageVersioning get _versioning => MessageVersioning(_repo);

  /// Runs each tool call along its [ToolRoute] (in-process built-in / remote
  /// MCP / bridge / web search / memory search).
  late final ChatToolExecutor _toolExecutor = ChatToolExecutor(
    // Resolved lazily: `ref` returns a new object after every rebuild, and a
    // long tool-call turn routinely spans rebuilds (topic updates re-run
    // build()), so capturing the Ref by value here would leave the executor
    // holding a disposed Ref.
    () => ref,
    assistantId: () => _assistantId,
    sessionId: () => _topicId ?? '',
  );

  StreamingRegistry get _registry =>
      ref.read(streamingRegistryProvider.notifier);

  /// Serialises views into LLM history (tool rounds, 正则, OCR fallback);
  /// extracted to [LlmHistoryBuilder]. Same lazy-Ref rationale as
  /// [_toolExecutor].
  late final LlmHistoryBuilder _historyBuilder = LlmHistoryBuilder(() => ref);

  /// History + 世界书注入 for send / regenerate / resend (not continue).
  late final WorldBookRequestBuilder _worldBookRequest =
      WorldBookRequestBuilder(
        () => ref,
        repo: () => _repo,
        assistantId: () => _assistantId,
        history: _historyBuilder,
      );

  /// Assembles the per-turn system prompt (skills / memory / MCP hints);
  /// extracted to [SystemPromptBuilder].
  late final SystemPromptBuilder _systemPromptBuilder = SystemPromptBuilder(
    () => ref,
    repo: () => _repo,
    assistantId: () => _assistantId,
    topicId: () => _topicId,
  );

  /// Projects persisted [Message]s into rendered [ChatMessageView]s;
  /// extracted to [MessageViewProjector].
  late final MessageViewProjector _viewProjector = MessageViewProjector(
    () => ref,
    repo: () => _repo,
    debatePhaseOf: debatePhaseOf,
  );

  /// The explicit dependency bundle the mode send services run against;
  /// see [ChatModeContext]. Same lazy-Ref rationale as [_toolExecutor].
  late final ChatModeContext _modeContext = ChatModeContext(
    () => ref,
    repo: () => _repo,
    assistantId: () => _assistantId,
    topicId: () => _topicId,
    snapshot: () => state.value,
    clearTruncated: () => _truncatedMessageId = null,
    ensureTopic: _ensureTopic,
    emitTurn: _emitTurn,
    emit: _emit,
    mcpSetup: _mcpSetup,
    contextSettings: _contextSettings,
    parameterFields: _parameterFields,
    sendingRegexRules: _sendingRegexRules,
    buildLlmMessages:
        (views, {required chatModel, regexRules, required toolMode}) =>
            _buildLlmMessages(
              views,
              chatModel: chatModel,
              regexRules: regexRules,
              toolMode: toolMode,
            ),
    requestContent: _requestContent,
    systemFor: _systemFor,
    buildSystemPrompt: _buildSystemPrompt,
    buildSystemPromptWith: _buildSystemPromptWith,
    worldBook: () => _worldBookRequest,
    joinInjectionSections: _joinInjectionSections,
    knowledgeReferenceBlocks: _knowledgeReferenceBlocks,
    memoryInjectionBlocks: _memoryInjectionBlocks,
    attachmentBlock: _attachmentBlock,
    streamInto: _streamInto,
    persistMessageBlocks:
        ({required messageId, required status, required blocks}) =>
            _persistMessageBlocks(
              messageId: messageId,
              status: status,
              blocks: blocks,
            ),
    reloadView: _reloadView,
    branchSiblingIds: (messageId) async =>
        _loadBranchSiblingIds(await _repo.getMessage(messageId)),
    reloadIntoState: _reloadIntoState,
    replace: _replace,
    orderBlocks: _orderBlocks,
    trimViews: _trimViews,
    filterSiblingsForContext: _filterSiblingsForContext,
    refreshTopicPreview: (topicId) =>
        _turnFinisher.refreshTopicPreview(topicId),
    generateTitle: (topicId) => _turnFinisher.generateTitle(topicId),
    maybeGenerateSuggestions: _turnFinisher.maybeGenerateSuggestions,
    maybeExtractMemory: _turnFinisher.maybeExtractMemory,
    deleteMessage: deleteMessage,
    regenerate: (messageId) => regenerate(messageId),
  );

  /// 多模型对比 / 模型组合发送，服务化到 [MultiModelSendService]。
  late final MultiModelSendService _multiModel = MultiModelSendService(
    _modeContext,
  );

  /// AI 辩论发送，服务化到 [DebateSendService]。
  late final DebateSendService _debate = DebateSendService(_modeContext);

  /// 图像/视频生成发送，服务化到 [MediaGenerationSendService]。
  late final MediaGenerationSendService _mediaGeneration =
      MediaGenerationSendService(_modeContext);

  /// 消息翻译，服务化到 [TranslateSendService]。
  late final TranslateSendService _translate = TranslateSendService(
    _modeContext,
  );

  /// 回合后处理（预览/标题/建议/记忆），服务化到 [TurnFinisher]。
  late final TurnFinisher _turnFinisher = TurnFinisher(
    () => ref,
    repo: () => _repo,
    assistantId: () => _assistantId,
    topicId: () => _topicId,
    emitSuggestions: _emitSuggestions,
  );

  /// Pushes [suggestions] into the live state, but only when [turnTopicId] is
  /// still the topic on screen and a new reply hasn't started streaming (which
  /// would have cleared them). Leaves the messages untouched.
  void _emitSuggestions(String turnTopicId, List<String> suggestions) {
    if (turnTopicId != _topicId) return;
    final current = state.value;
    if (current == null || current.isStreaming) return;
    state = AsyncData(current.copyWith(suggestions: suggestions));
  }

  /// Drives the gateway stream + MCP tool-call loop for one assistant reply;
  /// extracted to [TurnStreamBinder]. Same lazy-Ref rationale as
  /// [_toolExecutor]; state mutations and post-turn side effects are injected
  /// back as callbacks.
  late final TurnStreamBinder _streamBinder = TurnStreamBinder(
    () => ref,
    toolExecutor: () => _toolExecutor,
    registry: () => _registry,
    emitTurn: _emitTurn,
    replace: _replace,
    reloadView: _reloadView,
    persistMessageBlocks: _persistMessageBlocks,
    checkpointMessageBlocks: _checkpointMessageBlocks,
    markTruncated: (messageId) => _truncatedMessageId = messageId,
    refreshTopicPreview: (topicId) =>
        _turnFinisher.refreshTopicPreview(topicId),
    generateTitle: (topicId) => _turnFinisher.generateTitle(topicId),
    maybeGenerateSuggestions: _turnFinisher.maybeGenerateSuggestions,
    maybeExtractMemory: _turnFinisher.maybeExtractMemory,
  );

  /// Subscribes to the gateway stream for [request] and drives the MCP
  /// tool-call loop; extracted to [TurnStreamBinder.streamInto]. Shared by
  /// [send], [regenerate], [resend] and the mode mixins.
  Future<void> _streamInto({
    required String turnTopicId,
    required LlmChatRequest request,
    required Model effective,
    required ModelProvider provider,
    required String assistantMessageId,
    required String assistantBlockId,
    required DateTime assistantTime,
    required List<ChatMessageView> views,
    required ChatMessageView assistantView,
    required McpSetup mcp,
    List<MessageBlock> leadingBlocks = const <MessageBlock>[],
    bool finalizeTurn = true,
  }) => _streamBinder.streamInto(
    turnTopicId: turnTopicId,
    request: request,
    effective: effective,
    provider: provider,
    assistantMessageId: assistantMessageId,
    assistantBlockId: assistantBlockId,
    assistantTime: assistantTime,
    views: views,
    assistantView: assistantView,
    mcp: mcp,
    leadingBlocks: leadingBlocks,
    finalizeTurn: finalizeTurn,
  );

  /// Aborts the streaming reply of the *current* topic, if any. The partial
  /// output already generated is kept and persisted (mirrors Cherry Studio's
  /// stop behaviour). No-op when the current topic isn't streaming.
  void stopStreaming() {
    final topicId = _topicId;
    if (topicId == null) return;
    _registry.cancel(topicId);
  }

  /// Emits a streaming update for [turnTopicId]'s reply. The live conversation
  /// is always written to the per-topic [StreamingRegistry] (so the stream keeps
  /// running and stays visible in the topic list even after the user switches
  /// away); the on-screen [ChatState] is only touched when [turnTopicId] is the
  /// topic currently being displayed. This is what makes switching topics
  /// mid-stream instant while the old topic keeps generating in the background.
  void _emitTurn(
    String turnTopicId,
    List<ChatMessageView> views, {
    required bool streaming,
  }) {
    if (streaming) {
      _registry.update(turnTopicId, views);
    } else {
      _registry.finish(turnTopicId);
    }
    if (turnTopicId == _topicId) {
      _emit(views, isStreaming: streaming);
    }
  }

  @override
  Future<ChatState> build() async {
    // The background keep-alive notification is owned by the StreamingRegistry
    // (started on the first streaming topic, stopped on the last). It must NOT be
    // ended here: build() re-runs on every topic switch, so ending it on dispose
    // would kill the notification while a switched-away topic keeps generating.
    // In-place mutations of the current conversation (清空消息) bump this so the
    // view reloads without changing the selected topic id.
    ref.watch(chatRefreshProvider);
    final topic = await ref.watch(currentTopicProvider.future);
    if (topic == null) {
      _topicId = null;
      return ChatState.initial();
    }
    _topicId = topic.id;
    _assistantId = topic.assistantId;

    // If this topic is generating in the background, show its live in-flight
    // conversation (read once, not watched: subsequent chunks for the now-current
    // topic update the state directly via _emit). This is what lets the user
    // switch back to a still-generating topic and pick up where it is.
    final liveViews = ref.read(streamingRegistryProvider).viewsFor(topic.id);
    if (liveViews != null) {
      return ChatState(
        messages: List<ChatMessageView>.of(liveViews),
        isStreaming: true,
      );
    }

    // Display order now comes from the message tree (active path + inlined
    // multi-model siblings); getTopicMessages falls back to a chronological
    // sort when the tree can't project faithfully, so the set never changes.
    var loaded = await _repo.getTopicMessages(topic.id);

    // 崩溃恢复（对齐 Cherry Studio 启动时的 reconcile）：走到这里说明该话题没有
    // 活跃流，凡是仍停在 streaming 状态的消息都是上次运行（闪退/被杀）遗留的，
    // 把它们连同检查点已落盘的内容一起落定，避免对话丢失或永远转圈。
    if (await send_svc.settleInterruptedMessages(_repo, loaded.all)) {
      loaded = await _repo.getTopicMessages(topic.id);
    }

    // Group every content message by parent so each displayed node can report
    // its regular (non multi-model) branch siblings — the 叉路 switcher data.
    final childrenByParent = <String, List<Message>>{};
    for (final m in loaded.all) {
      (childrenByParent[m.parentId ?? ''] ??= <Message>[]).add(m);
    }
    final blocks = await _repo.getMessageBlocksByMessageIds([
      for (final message in loaded.displayed) message.id,
    ]);
    final views = <ChatMessageView>[];
    for (final message in loaded.displayed) {
      final view = await _viewProjector.viewOf(
        message,
        prefetched: blocks[message.id] ?? const <MessageBlock>[],
      );
      views.add(
        view.copyWith(
          branchSiblingIds: _branchSiblingIdsOf(message, childrenByParent),
        ),
      );
    }
    return ChatState(messages: views);
  }

  /// The ids of [message]'s regular branch siblings (its parent's children with
  /// `siblingsGroupId == 0`, chronologically ordered) when there is a 叉路 — used
  /// by the `◀ k/n ▶` branch switcher. Returns empty when [message] is part of a
  /// multi-model group or there is only one branch. Multi-model groups are a
  /// separate concern handled by the comparison group widget.
  List<String> _branchSiblingIdsOf(
    Message message,
    Map<String, List<Message>> childrenByParent,
  ) {
    final parent = message.parentId;
    if (parent == null || message.siblingsGroupId != 0) {
      return const <String>[];
    }
    final siblings =
        (childrenByParent[parent] ?? const <Message>[])
            .where((c) => c.siblingsGroupId == 0)
            .toList()
          ..sort(compareMessagesChronologically);
    if (siblings.length <= 1) return const <String>[];
    return [for (final s in siblings) s.id];
  }

  /// [_branchSiblingIdsOf] for one stored message. [build] works it out for the
  /// whole topic at once; views rebuilt or created on their own (编辑、切换版本、
  /// 重新生成、刚发送) come through here, otherwise their `◀ k/n ▶` switcher
  /// disappears until the topic is reopened.
  Future<List<String>> _loadBranchSiblingIds(Message? message) async {
    final parent = message?.parentId;
    if (message == null || parent == null || message.siblingsGroupId != 0) {
      return const <String>[];
    }
    return _branchSiblingIdsOf(message, {
      parent: await _repo.getChildren(message.topicId, parent),
    });
  }

  // isStreaming 要到首批消息提交后才置位，先同步占住当前话题。
  final Map<String?, Object> _submissions = {};

  Future<void> _guardTurn(Future<void> Function() submit) async {
    final id = _topicId;
    if (_submissions.containsKey(id)) return;
    final owner = Object();
    _submissions[id] = owner;
    try {
      await submit();
    } finally {
      _submissions.removeWhere((_, value) => identical(value, owner));
    }
  }

  /// Sends [text] as a user message and streams the assistant reply. A
  /// blank message with no [attachments], a missing current model, or an
  /// in-flight stream are no-ops (the composer also disables the button in those
  /// cases).
  ///
  /// Each entry of [attachments] (currently only long pasted text converted to a
  /// `.txt`) is persisted as a `FILE` block on the user message and its decoded
  /// text is appended to the request content so the model receives it.
  Future<void> send(
    String text, {
    List<ComposerAttachment> attachments = const <ComposerAttachment>[],
    void Function()? onAccepted,
  }) => _guardTurn(() => _send(text, attachments, onAccepted));

  Future<void> _send(
    String text,
    List<ComposerAttachment> attachments,
    void Function()? onAccepted,
  ) async {
    final originalTopic = _topicId;
    final trimmed = text.trim();
    if (trimmed.isEmpty && attachments.isEmpty) return;

    // 发送拦截缝（AI 辩论插话等）：拦截器消费后不再触发常规回复，
    // 且不受 isStreaming 限制（辩论进行中大部分时间在流式）。
    final interceptor = ref.read(chatSendInterceptorHolderProvider);
    if (interceptor != null && trimmed.isNotEmpty && attachments.isEmpty) {
      if (await interceptor(trimmed)) {
        onAccepted?.call();
        return;
      }
    }

    await ref.read(inputModeControllerProvider.notifier).hydrated;
    if (!ref.mounted || originalTopic != _topicId) return;

    final snapshot = state.value ?? ChatState.initial();
    if (snapshot.isStreaming) return;
    // Only past the streaming guard: an Enter press during streaming must not
    // clear the truncation mark (it would hide 继续生成 without sending anything).
    _truncatedMessageId = null;

    // 图像/视频/音频生成模式（输入框互斥模式）优先：这一轮不走 LLM 对话，而是
    // 直接调相应供应商的生成 API（web handleMessageSend 的模式分发）。
    final inputMode = ref.read(inputModeControllerProvider);
    if (trimmed.isNotEmpty &&
        (inputMode == InputMode.image ||
            inputMode == InputMode.video ||
            inputMode == InputMode.audio)) {
      await _mediaGeneration.sendMediaGeneration(
        inputMode!,
        trimmed,
        attachments: attachments,
        snapshot: snapshot,
        onAccepted: onAccepted,
      );
      return;
    }

    // Staged 多模型发送 mentions take priority: fan this turn out to every chosen
    // model, then clear the staged selection (a one-shot, like the web).
    final mentions = ref.read(multiModelMentionsProvider);
    if (mentions.isNotEmpty) {
      await _multiModel.sendMultiModel(
        trimmed,
        mentions,
        attachments: attachments,
        onAccepted: () {
          if (identical(ref.read(multiModelMentionsProvider), mentions)) {
            ref.read(multiModelMentionsProvider.notifier).clear();
          }
          onAccepted?.call();
        },
      );
      return;
    }

    // Check if a combo is active — if so, delegate to the combo flow.
    final comboState = ref.read(modelComboControllerProvider);
    final activeComboId = comboState.selectedComboId;
    if (activeComboId != null) {
      final resolution = await ref.read(
        resolveComboProvider(activeComboId).future,
      );
      if (originalTopic != _topicId) return;
      if (resolution != null &&
          resolution.combo.strategy == ModelComboStrategy.sequential) {
        await _multiModel.sendCombo(
          trimmed,
          resolution,
          attachments: attachments,
          onAccepted: onAccepted,
        );
        return;
      }
    }

    final current = await ref.read(appCurrentModelProvider.future);
    if (current == null || originalTopic != _topicId) return;

    final topicId = await _ensureTopic();
    final now = DateTime.now();

    // 1. User message: an optional main_text block plus one FILE block per
    //    attachment, persisted in that order.
    final userMessageId = generateId('msg');
    final hasText = trimmed.isNotEmpty;
    final userBlocks = <MessageBlock>[
      if (hasText)
        MessageBlock.mainText(
          id: generateId('block'),
          messageId: userMessageId,
          status: MessageBlockStatus.success,
          createdAt: now,
          content: trimmed,
        ),
      for (final attachment in attachments)
        _attachmentBlock(
          messageId: userMessageId,
          createdAt: now,
          attachment: attachment,
        ),
    ];
    final userMessage = Message(
      id: userMessageId,
      role: MessageRole.user,
      assistantId: _assistantId,
      topicId: topicId,
      createdAt: now,
      status: MessageStatus.success,
      blocks: <String>[for (final block in userBlocks) block.id],
    );
    // 2. Assistant message in streaming state, persisted.
    final assistantTime = now.add(const Duration(microseconds: 1));
    final assistantMessageId = generateId('msg');
    final assistantBlockId = generateId('block');
    final effective = effectiveModelFor(current);
    final assistantMessage = Message(
      id: assistantMessageId,
      role: MessageRole.assistant,
      assistantId: _assistantId,
      topicId: topicId,
      createdAt: assistantTime,
      status: MessageStatus.streaming,
      model: effective,
      askId: userMessageId,
      blocks: <String>[assistantBlockId],
    );
    await _repo.runInTransaction(() async {
      await _repo.saveMessage(userMessage);
      for (final block in userBlocks) {
        await _repo.saveMessageBlock(block);
      }

      await _repo.saveMessage(assistantMessage);
      await _repo.saveMessageBlock(
        MessageBlock.mainText(
          id: assistantBlockId,
          messageId: assistantMessageId,
          status: MessageBlockStatus.streaming,
          createdAt: assistantTime,
          content: '',
        ),
      );
    });
    final userView = ChatMessageView(
      id: userMessageId,
      role: MessageRole.user,
      status: MessageStatus.success,
      text: trimmed,
      blocks: userBlocks,
      createdAt: now,
      branchSiblingIds: await _loadBranchSiblingIds(
        await _repo.getMessage(userMessageId),
      ),
    );
    final assistantView = ChatMessageView(
      id: assistantMessageId,
      role: MessageRole.assistant,
      status: MessageStatus.streaming,
      createdAt: assistantTime,
      modelName: effective.name,
      providerName: current.provider.name,
    );
    final views = [...snapshot.messages, userView, assistantView];
    _emitTurn(topicId, views, streaming: true);
    onAccepted?.call();

    // 3. Build the request from the current model + history (the user turn we
    // just added included; the empty assistant placeholder excluded).
    // 请求准备阶段（MCP 配置 / 正则 / 世界书 / 记忆与知识库注入 / 系统提示词）抛
    // 异常时兜底：上面已经把话题标成「生成中」，不处理的话它会一直停在生成中。
    var streamStarted = false;
    final cancelToken = _registry.turnToken(topicId);
    try {
      final mcp = await cancelToken.waitFor(_mcpSetup());
      final ctx = _contextSettings();
      final params = _parameterFields();
      final contextViews = _trimViews(
        _filterSiblingsForContext(views),
        ctx.contextCount,
      );
      final regexRules = await cancelToken.waitFor(_sendingRegexRules());
      final worldBook = await cancelToken.waitFor(
        _worldBookRequest.build(
          contextViews,
          topicId: topicId,
          userMessageId: userMessageId,
          chatModel: effective,
          regexRules: regexRules,
          toolMode: mcp.mode,
        ),
      );
      final messages = worldBook.messages;
      final memInjection = await cancelToken.waitFor(
        collectChatMemoryInjection(
          ref,
          assistantId: _assistantId,
          query: trimmed,
        ),
      );
      final kbInjection = await cancelToken.waitFor(
        collectChatKnowledgeInjection(
          ref,
          baseIds: ref.read(mountedKnowledgeBasesProvider),
          query: trimmed,
        ),
      );
      final request = LlmChatRequest(
        model: effective,
        system: _systemFor(
          mcp,
          await cancelToken.waitFor(
            _buildSystemPromptWith(
              _joinInjectionSections(memInjection.section, kbInjection.section),
              modelName: effective.name,
              modelId: effective.id,
              providerName: current.provider.name,
              worldBook: worldBook.turn,
            ),
          ),
        ),
        messages: messages,
        maxTokens: ctx.maxTokens,
        temperature: params.temperature,
        topP: params.topP,
        topK: params.topK,
        frequencyPenalty: params.frequencyPenalty,
        presencePenalty: params.presencePenalty,
        seed: params.seed,
        stopSequences: params.stopSequences,
        responseFormat: params.responseFormat,
        parallelToolCalls: params.parallelToolCalls,
        logprobs: params.logprobs,
        user: params.user,
        reasoningEffort: params.reasoningEffort,
        thinkingBudget: params.thinkingBudget,
        includeThoughts: params.includeThoughts,
        cacheControl: params.cacheControl,
        structuredOutputMode: params.structuredOutputMode,
        webSearchEnabled: params.webSearchEnabled,
        codeExecutionEnabled: params.codeExecutionEnabled,
        useSearchGrounding: params.useSearchGrounding,
        safetyLevel: params.safetyLevel,
        stream: params.streamOutput,
        customParameters: params.customParameters,
        tools: mcp.useFunctionTools ? mcp.tools : null,
        useResponsesAPI: current.provider.useResponsesAPI ?? false,
        extraHeaders: effective.providerExtraHeaders,
        extraBody: effective.providerExtraBody,
      );

      streamStarted = true;
      await _streamInto(
        request: request,
        effective: effective,
        provider: current.provider,
        turnTopicId: topicId,
        assistantMessageId: assistantMessageId,
        assistantBlockId: assistantBlockId,
        assistantTime: assistantTime,
        views: views,
        assistantView: assistantView,
        mcp: mcp,
        leadingBlocks: [
          ..._memoryInjectionBlocks(
            messageId: assistantMessageId,
            createdAt: assistantTime,
            injection: memInjection,
          ),
          ..._knowledgeReferenceBlocks(
            messageId: assistantMessageId,
            createdAt: assistantTime,
            injection: kbInjection,
          ),
          ...WorldBookRequestBuilder.injectionBlocks(
            worldBook.turn,
            messageId: assistantMessageId,
            createdAt: assistantTime,
          ),
        ],
      );
    } on Object catch (error, stackTrace) {
      // 流式阶段自己有错误处理，异常原样抛出；这里只接准备阶段。
      if (streamStarted) rethrow;
      await _failTurnBeforeStream(
        error: error,
        stackTrace: stackTrace,
        topicId: topicId,
        assistantMessageId: assistantMessageId,
        assistantTime: assistantTime,
        views: views,
        assistantView: assistantView,
        current: current,
        effective: effective,
      );
    }
  }

  /// The leading [KnowledgeReferenceBlock]s for a turn (empty when no 挂载库
  /// hit), seeded ahead of the assistant content so the chat shows 本轮注入的
  /// 知识库引用块（功能缺口⑫）.
  List<MessageBlock> _knowledgeReferenceBlocks({
    required String messageId,
    required DateTime createdAt,
    required ChatKnowledgeInjection injection,
  }) {
    if (injection.isEmpty) return const <MessageBlock>[];
    return <MessageBlock>[
      for (final reference in injection.references)
        MessageBlock.knowledgeReference(
          id: generateId('block'),
          messageId: messageId,
          status: MessageBlockStatus.success,
          createdAt: createdAt,
          content: reference.content,
          knowledgeBaseId: reference.knowledgeBaseId ?? '',
          source: reference.knowledgeBaseName,
          similarity: reference.similarity,
        ),
    ];
  }

  /// Joins two optional prompt sections (记忆 + 知识库引用) with a blank line.
  String? _joinInjectionSections(String? a, String? b) {
    if (a == null || a.isEmpty) return b;
    if (b == null || b.isEmpty) return a;
    return '$a\n\n$b';
  }

  /// The leading [MemoryInjectionBlock] for a turn (empty when nothing was
  /// injected), seeded into the assistant message ahead of its content so the
  /// chat shows the 对话内「本轮注入 N 条记忆」可展开块.
  List<MessageBlock> _memoryInjectionBlocks({
    required String messageId,
    required DateTime createdAt,
    required ChatMemoryInjection injection,
  }) {
    if (injection.isEmpty || injection.count == 0) {
      return const <MessageBlock>[];
    }
    return <MessageBlock>[
      MessageBlock.memoryInjection(
        id: generateId('block'),
        messageId: messageId,
        status: MessageBlockStatus.success,
        createdAt: createdAt,
        count: injection.count,
        memories: injection.memories,
      ),
    ];
  }

  Future<void> regenerate(String messageId, {CurrentModel? withModel}) =>
      _guardTurn(() => _regenerate(messageId, withModel: withModel));

  Future<void> _regenerate(String messageId, {CurrentModel? withModel}) async {
    final snapshot = state.value;
    if (snapshot == null || snapshot.isStreaming) return;
    // Same ordering as [send]: a no-op call must not clear the truncation mark.
    _truncatedMessageId = null;

    final index = snapshot.messages.indexWhere((view) => view.id == messageId);
    if (index == -1) return;

    final target = await _repo.getMessage(messageId);
    if (target == null || target.role != MessageRole.assistant) return;

    // 媒体生成结果（IMAGE/VIDEO 块）的重新生成不走 LLM，而是按媒体槽位
    // 重跑生成链路 —— 否则一条生图结果会被「重新生成」成一段文字回复。
    final targetBlocks = await _repo.getMessageBlocksByMessageId(messageId);
    final stoppedMode = targetBlocks
        .whereType<MainTextBlock>()
        .where((b) => b.metadata?['generationStopped'] == true)
        .firstOrNull
        ?.metadata?['mediaMode'];
    final mediaMode = targetBlocks.any((b) => b is ImageBlock)
        ? InputMode.image
        : targetBlocks.any((b) => b is VideoBlock)
        ? InputMode.video
        : targetBlocks.any(
            (b) => b is FileBlock && b.mimeType.startsWith('audio/'),
          )
        ? InputMode.audio
        : switch (stoppedMode) {
            'image' => InputMode.image,
            'video' => InputMode.video,
            'audio' => InputMode.audio,
            _ => null,
          };
    final withModelIsMedia =
        withModel != null &&
        (isGenerateImageModel(withModel.model) ||
            isGenerateVideoModel(withModel.model) ||
            isGenerateAudioModel(withModel.model));
    // 但「换模型重新生成」选了聊天模型时尊重该选择，走下面的 LLM 链路。
    final useMedia =
        mediaMode != null && (withModel == null || withModelIsMedia);
    if (useMedia || withModelIsMedia) {
      InputMode modeFor(Model model) => isGenerateImageModel(model)
          ? InputMode.image
          : isGenerateVideoModel(model)
          ? InputMode.video
          : InputMode.audio;
      final mode = mediaMode ?? modeFor(withModel!.model);
      // 换模型重新生成选了媒体模型：种类一致时写入槽位后重跑。种类不一致
      // （比如给图片回复选了视频模型）忽略该 override —— 消息内容种类
      // 不变，写错槽位会让槽位解析直接失败。
      final withModelKind = withModelIsMedia ? modeFor(withModel.model) : null;
      if (withModelIsMedia && withModelKind == mode) {
        final ctrl = ref.read(mediaModelControllerProvider.notifier);
        switch (mode) {
          case InputMode.image:
            ctrl.setImageModel(withModel.provider.id, withModel.model.id);
          case InputMode.video:
            ctrl.setVideoModel(withModel.provider.id, withModel.model.id);
          case InputMode.audio:
            ctrl.setAudioModel(withModel.provider.id, withModel.model.id);
          default:
        }
      }
      final prompt = await _mediaPromptFor(target, mode);
      if (prompt == null) return;
      await _mediaGeneration.regenerateMediaGeneration(
        mode,
        prompt,
        target: target,
        index: index,
        views: List<ChatMessageView>.of(snapshot.messages),
      );
      return;
    }

    // A multi-model 对比 sibling regenerates on its OWN model — that is what
    // makes 「重试失败」 re-run each sibling on the model it belongs to, instead
    // of turning every column into the current model. A plain (single-reply)
    // regenerate follows the app-level current model, so switching the model
    // then tapping 重新生成 re-runs on the newly selected one. [withModel]
    // (换模型重新生成) overrides both.
    final current =
        withModel ??
        (target.siblingsGroupId != 0
            ? (await _multiModel.currentModelForOwnModel(target.model) ??
                  await ref.read(appCurrentModelProvider.future))
            : await ref.read(appCurrentModelProvider.future));
    if (current == null) return;

    final now = DateTime.now();
    final effective = effectiveModelFor(current);

    // Archive the currently displayed content as a version, then reset the
    // assistant message: drop its old blocks and attach a single fresh
    // streaming main_text block, re-pointed at the current model, with the
    // freshly streamed reply becoming the new latest (currentVersionId null).
    final prepared = await _versioning.prepareForRegenerate(target, now);
    final oldBlocks = await _repo.getMessageBlocksByMessageId(messageId);
    for (final block in oldBlocks) {
      await _repo.deleteMessageBlock(block.id);
    }
    final assistantBlockId = generateId('block');
    await _repo.saveMessageBlock(
      MessageBlock.mainText(
        id: assistantBlockId,
        messageId: messageId,
        status: MessageBlockStatus.streaming,
        createdAt: now,
        content: '',
      ),
    );
    await _repo.saveMessage(
      prepared.copyWith(
        status: MessageStatus.streaming,
        updatedAt: now,
        model: effective,
        blocks: <String>[assistantBlockId],
        currentVersionId: null,
      ),
    );

    // Reset the view to a streaming placeholder; the request history is the
    // conversation up to (excluding) this assistant message.
    final views = List<ChatMessageView>.of(snapshot.messages);
    // Carry the tree/group fields over so a multi-model sibling stays inside
    // its 对比 group (and keeps its selection) while it re-streams.
    final assistantView = ChatMessageView(
      id: messageId,
      role: MessageRole.assistant,
      status: MessageStatus.streaming,
      createdAt: target.createdAt,
      modelName: effective.name,
      providerName: current.provider.name,
      modelId: effective.id,
      providerId: current.provider.id,
      askId: target.askId,
      siblingsGroupId: target.siblingsGroupId,
      multiModelMessageStyle: target.multiModelMessageStyle,
      foldSelected: target.foldSelected ?? false,
    );
    views[index] = assistantView;
    _emitTurn(target.topicId, views, streaming: true);

    // 请求准备阶段（MCP 配置 / 正则 / 世界书 / 记忆与知识库注入 / 系统提示词）抛
    // 异常时兜底：上面已经把话题标成「生成中」，不处理的话它会一直停在生成中。
    var streamStarted = false;
    final cancelToken = _registry.turnToken(target.topicId);
    try {
      final mcp = await cancelToken.waitFor(_mcpSetup());
      final ctx = _contextSettings();
      final params = _parameterFields();
      final contextViews = _trimViews(
        _filterSiblingsForContext(
          views.sublist(0, index),
          excludeGroupId: target.siblingsGroupId != 0
              ? target.siblingsGroupId
              : null,
        ),
        ctx.contextCount,
      );
      final regexRules = await cancelToken.waitFor(_sendingRegexRules());
      final worldBook = await cancelToken.waitFor(
        _worldBookRequest.build(
          contextViews,
          topicId: target.topicId,
          userMessageId:
              target.askId ??
              WorldBookRequestBuilder.ownerUserId(views.sublist(0, index)),
          chatModel: effective,
          regexRules: regexRules,
          toolMode: mcp.mode,
          trigger: WorldBookTrigger.regenerate,
        ),
      );
      final messages = worldBook.messages;
      final request = LlmChatRequest(
        model: effective,
        system: _systemFor(
          mcp,
          await cancelToken.waitFor(
            _buildSystemPrompt(
              modelName: effective.name,
              modelId: effective.id,
              providerName: current.provider.name,
              worldBook: worldBook.turn,
            ),
          ),
        ),
        messages: messages,
        maxTokens: ctx.maxTokens,
        temperature: params.temperature,
        topP: params.topP,
        topK: params.topK,
        frequencyPenalty: params.frequencyPenalty,
        presencePenalty: params.presencePenalty,
        seed: params.seed,
        stopSequences: params.stopSequences,
        responseFormat: params.responseFormat,
        parallelToolCalls: params.parallelToolCalls,
        logprobs: params.logprobs,
        user: params.user,
        reasoningEffort: params.reasoningEffort,
        thinkingBudget: params.thinkingBudget,
        includeThoughts: params.includeThoughts,
        cacheControl: params.cacheControl,
        structuredOutputMode: params.structuredOutputMode,
        webSearchEnabled: params.webSearchEnabled,
        codeExecutionEnabled: params.codeExecutionEnabled,
        useSearchGrounding: params.useSearchGrounding,
        safetyLevel: params.safetyLevel,
        stream: params.streamOutput,
        customParameters: params.customParameters,
        tools: mcp.useFunctionTools ? mcp.tools : null,
        useResponsesAPI: current.provider.useResponsesAPI ?? false,
        extraHeaders: effective.providerExtraHeaders,
        extraBody: effective.providerExtraBody,
      );

      streamStarted = true;
      await _streamInto(
        request: request,
        effective: effective,
        provider: current.provider,
        turnTopicId: target.topicId,
        assistantMessageId: messageId,
        assistantBlockId: assistantBlockId,
        assistantTime: now,
        views: views,
        assistantView: assistantView,
        mcp: mcp,
        leadingBlocks: WorldBookRequestBuilder.injectionBlocks(
          worldBook.turn,
          messageId: messageId,
          createdAt: now,
        ),
      );
    } on Object catch (error, stackTrace) {
      // 流式阶段自己有错误处理，异常原样抛出；这里只接准备阶段。
      if (streamStarted) rethrow;
      await _failTurnBeforeStream(
        error: error,
        stackTrace: stackTrace,
        topicId: target.topicId,
        assistantMessageId: messageId,
        assistantTime: now,
        views: views,
        assistantView: assistantView,
        current: current,
        effective: effective,
      );
    }
  }

  /// The prompt a media-generation reply ([target]) was generated from:
  /// the `generate_image` tool's `prompt` argument for tool-produced images,
  /// else the `main_text` of the user message linked by `askId` (direct media
  /// sends), else the nearest preceding user message in the loaded views
  /// (imported replies whose `askId` is null). Null when none is recoverable.
  Future<String?> _mediaPromptFor(Message target, InputMode mode) async {
    final targetBlocks = await _repo.getMessageBlocksByMessageId(target.id);
    // 一条回复里可能有多次 generate_image 调用（失败后纠正重试）：只有
    // status == success 的那次产出了当前显示的图片，优先用它的 prompt。
    // 工具名按重跑种类过滤——同一条回复里图像和视频调用并存时，不能
    // 拿另一种媒体的 prompt 去重跑。
    final toolName = switch (mode) {
      InputMode.image => 'generate_image',
      InputMode.video => 'generate_video',
      _ => null,
    };
    String? fallbackPrompt;
    for (final block in targetBlocks) {
      if (block is ToolBlock && block.toolName == toolName) {
        final prompt = (block.arguments?['prompt'] as String?)?.trim() ?? '';
        if (prompt.isEmpty) continue;
        if (block.status == MessageBlockStatus.success) return prompt;
        fallbackPrompt ??= prompt;
      }
    }
    if (fallbackPrompt != null) return fallbackPrompt;
    final askId = target.askId;
    if (askId != null) {
      final blocks = await _repo.getMessageBlocksByMessageId(askId);
      for (final block in blocks) {
        if (block is MainTextBlock && block.content.trim().isNotEmpty) {
          return block.content.trim();
        }
      }
    }
    final views = state.value?.messages ?? const <ChatMessageView>[];
    final index = views.indexWhere((v) => v.id == target.id);
    // 只认紧邻的上一条用户消息：纯附件轮次的 text 为空，此时再往前翻会
    // 拿到无关的旧 prompt 去重跑，返回 null（重新生成不动）更安全。
    for (var i = index - 1; i >= 0; i--) {
      final view = views[i];
      if (view.role != MessageRole.user) continue;
      final text = view.text.trim();
      return text.isEmpty ? null : text;
    }
    return null;
  }

  /// Resends user message [messageId]: re-runs the assistant reply tied to it.
  ///
  /// Port of the toolbar 重新发送 action (`regenerateResponse` with
  /// `source: 'user'`): finds the assistant message whose `askId` points at this
  /// user message and regenerates it in place (archiving its previous content as
  /// a version, exactly like 重新生成); if no reply exists yet, a fresh assistant
  /// message linked via `askId` is created and streamed from the conversation so
  /// far. A no-op while a reply is streaming, when the conversation has not
  /// loaded, when no model is selected, or when [messageId] is not a loaded user
  /// message.
  Future<void> resend(String messageId) => _guardTurn(() => _resend(messageId));

  Future<void> _resend(String messageId) async {
    final snapshot = state.value;
    if (snapshot == null || snapshot.isStreaming) return;

    final current = await ref.read(appCurrentModelProvider.future);
    if (current == null) return;

    final userMessage = await _repo.getMessage(messageId);
    if (userMessage == null || userMessage.role != MessageRole.user) return;

    // Reuse 重新生成 when this user message already has a reply.
    final replyId = await _findAssistantReplyId(userMessage, snapshot.messages);
    if (replyId != null) {
      await _regenerate(replyId);
      return;
    }

    // No reply yet: create a fresh assistant message linked via askId and stream
    // it from the conversation so far (the user turn is already in the view).
    final now = DateTime.now();
    final effective = effectiveModelFor(current);
    final assistantMessageId = generateId('msg');
    final assistantBlockId = generateId('block');
    final assistantMessage = Message(
      id: assistantMessageId,
      role: MessageRole.assistant,
      assistantId: _assistantId,
      topicId: userMessage.topicId,
      createdAt: now,
      status: MessageStatus.streaming,
      model: effective,
      askId: messageId,
      blocks: <String>[assistantBlockId],
    );
    await _repo.saveMessage(assistantMessage);
    await _repo.saveMessageBlock(
      MessageBlock.mainText(
        id: assistantBlockId,
        messageId: assistantMessageId,
        status: MessageBlockStatus.streaming,
        createdAt: now,
        content: '',
      ),
    );

    final assistantView = ChatMessageView(
      id: assistantMessageId,
      role: MessageRole.assistant,
      status: MessageStatus.streaming,
      createdAt: now,
      modelName: effective.name,
      providerName: current.provider.name,
    );
    final views = [...snapshot.messages, assistantView];
    _emitTurn(userMessage.topicId, views, streaming: true);

    // 请求准备阶段（MCP 配置 / 正则 / 世界书 / 记忆与知识库注入 / 系统提示词）抛
    // 异常时兜底：上面已经把话题标成「生成中」，不处理的话它会一直停在生成中。
    var streamStarted = false;
    final cancelToken = _registry.turnToken(userMessage.topicId);
    try {
      final mcp = await cancelToken.waitFor(_mcpSetup());
      final ctx = _contextSettings();
      final params = _parameterFields();
      final contextViews = _trimViews(
        _filterSiblingsForContext(snapshot.messages),
        ctx.contextCount,
      );
      final regexRules = await cancelToken.waitFor(_sendingRegexRules());
      final worldBook = await cancelToken.waitFor(
        _worldBookRequest.build(
          contextViews,
          topicId: userMessage.topicId,
          userMessageId: messageId,
          chatModel: effective,
          regexRules: regexRules,
          toolMode: mcp.mode,
        ),
      );
      final messages = worldBook.messages;
      final request = LlmChatRequest(
        model: effective,
        system: _systemFor(
          mcp,
          await cancelToken.waitFor(
            _buildSystemPrompt(
              modelName: effective.name,
              modelId: effective.id,
              providerName: current.provider.name,
              worldBook: worldBook.turn,
            ),
          ),
        ),
        messages: messages,
        maxTokens: ctx.maxTokens,
        temperature: params.temperature,
        topP: params.topP,
        topK: params.topK,
        frequencyPenalty: params.frequencyPenalty,
        presencePenalty: params.presencePenalty,
        seed: params.seed,
        stopSequences: params.stopSequences,
        responseFormat: params.responseFormat,
        parallelToolCalls: params.parallelToolCalls,
        logprobs: params.logprobs,
        user: params.user,
        reasoningEffort: params.reasoningEffort,
        thinkingBudget: params.thinkingBudget,
        includeThoughts: params.includeThoughts,
        cacheControl: params.cacheControl,
        structuredOutputMode: params.structuredOutputMode,
        webSearchEnabled: params.webSearchEnabled,
        codeExecutionEnabled: params.codeExecutionEnabled,
        useSearchGrounding: params.useSearchGrounding,
        safetyLevel: params.safetyLevel,
        stream: params.streamOutput,
        customParameters: params.customParameters,
        tools: mcp.useFunctionTools ? mcp.tools : null,
        useResponsesAPI: current.provider.useResponsesAPI ?? false,
        extraHeaders: effective.providerExtraHeaders,
        extraBody: effective.providerExtraBody,
      );

      streamStarted = true;
      await _streamInto(
        request: request,
        effective: effective,
        provider: current.provider,
        turnTopicId: userMessage.topicId,
        assistantMessageId: assistantMessageId,
        assistantBlockId: assistantBlockId,
        assistantTime: now,
        views: views,
        assistantView: assistantView,
        mcp: mcp,
        leadingBlocks: WorldBookRequestBuilder.injectionBlocks(
          worldBook.turn,
          messageId: assistantMessageId,
          createdAt: now,
        ),
      );
    } on Object catch (error, stackTrace) {
      // 流式阶段自己有错误处理，异常原样抛出；这里只接准备阶段。
      if (streamStarted) rethrow;
      await _failTurnBeforeStream(
        error: error,
        stackTrace: stackTrace,
        topicId: userMessage.topicId,
        assistantMessageId: assistantMessageId,
        assistantTime: now,
        views: views,
        assistantView: assistantView,
        current: current,
        effective: effective,
      );
    }
  }

  /// The message id whose response was truncated, or `null`.
  String? get truncatedMessageId => _truncatedMessageId;

  /// Continues generating from a previously truncated assistant message.
  ///
  /// Loads the conversation up to [messageId], appends its partial content as
  /// an assistant message, and streams a new completion that picks up from
  /// where the model was cut off. The new content is appended to the existing
  /// blocks (not replacing them).
  Future<void> continueGenerating(String messageId) =>
      _guardTurn(() => _continueGenerating(messageId));

  Future<void> _continueGenerating(String messageId) async {
    final snapshot = state.value;
    if (snapshot == null || snapshot.isStreaming) return;

    _truncatedMessageId = null;

    // Load the existing assistant message.
    final message = await _repo.getMessage(messageId);
    if (message == null || message.role != MessageRole.assistant) return;

    // Continue on the model that produced the truncated reply — splicing a
    // different model's continuation into the same message would silently mix
    // outputs (and mismatch the stored `message.model`). Fall back to the
    // app-level current model only when the own model is gone.
    final current =
        await _multiModel.currentModelForOwnModel(message.model) ??
        await ref.read(appCurrentModelProvider.future);
    if (current == null) return;

    final effective = effectiveModelFor(current);
    final now = DateTime.now();

    // Build conversation history through this message so persisted tool calls,
    // results, and any trailing partial text are all replayed to the model.
    final views = snapshot.messages;
    final msgIndex = views.indexWhere((v) => v.id == messageId);
    if (msgIndex < 0) return;

    final mcp = await _mcpSetup();
    final ctx = _contextSettings();
    final params = _parameterFields();
    final history = _trimViews(
      _filterSiblingsForContext(
        views.sublist(0, msgIndex),
        excludeGroupId: message.siblingsGroupId != 0
            ? message.siblingsGroupId
            : null,
      ),
      ctx.contextCount,
    );
    final regexRules = await _sendingRegexRules();
    // 世界书 is woven into the history only; the partial reply stays last so
    // nothing is ever injected after the text being continued.
    final worldBook = await _worldBookRequest.evaluate(
      [...history, views[msgIndex]],
      topicId: message.topicId,
      userMessageId:
          message.askId ?? WorldBookRequestBuilder.ownerUserId(history),
      trigger: WorldBookTrigger.continueGeneration,
    );
    final messages = [
      ...await _worldBookRequest.inject(
        history,
        worldBook,
        chatModel: effective,
        regexRules: regexRules,
        toolMode: mcp.mode,
        dropEmptyAssistant: false,
      ),
      ...await _buildLlmMessages(
        [views[msgIndex]],
        chatModel: effective,
        regexRules: regexRules,
        dropEmptyAssistant: false,
        toolMode: mcp.mode,
      ),
    ];

    // Create a new block id for the continuation segment.
    final continuationBlockId = generateId('block');

    // Carry the already-generated blocks into the turn so the continuation is
    // *appended* to them. The turn's block set is what gets persisted, so
    // omitting these would make the first checkpoint drop everything the
    // truncated reply had produced.
    final existingBlocks = _orderBlocks(
      message.blocks,
      await _repo.getMessageBlocksByMessageId(messageId),
    );

    final systemPrompt = await _buildSystemPrompt(
      modelName: effective.name,
      modelId: effective.id,
      providerName: current.provider.name,
      worldBook: worldBook,
    );
    await _repo.saveMessage(
      message.copyWith(status: MessageStatus.streaming, updatedAt: now),
    );

    // Create the continuation view — reuse existing view data.
    final assistantView = views[msgIndex].copyWith(
      status: MessageStatus.streaming,
    );
    final updatedViews = [
      ...views.sublist(0, msgIndex),
      assistantView,
      ...views.sublist(msgIndex + 1),
    ];
    _emitTurn(message.topicId, updatedViews, streaming: true);

    await _streamInto(
      request: LlmChatRequest(
        model: effective,
        system: _systemFor(mcp, systemPrompt),
        messages: messages,
        maxTokens: ctx.maxTokens,
        temperature: params.temperature,
        topP: params.topP,
        topK: params.topK,
        frequencyPenalty: params.frequencyPenalty,
        presencePenalty: params.presencePenalty,
        seed: params.seed,
        stopSequences: params.stopSequences,
        responseFormat: params.responseFormat,
        parallelToolCalls: params.parallelToolCalls,
        logprobs: params.logprobs,
        user: params.user,
        reasoningEffort: params.reasoningEffort,
        thinkingBudget: params.thinkingBudget,
        includeThoughts: params.includeThoughts,
        cacheControl: params.cacheControl,
        structuredOutputMode: params.structuredOutputMode,
        webSearchEnabled: params.webSearchEnabled,
        codeExecutionEnabled: params.codeExecutionEnabled,
        useSearchGrounding: params.useSearchGrounding,
        safetyLevel: params.safetyLevel,
        stream: params.streamOutput,
        customParameters: params.customParameters,
        tools: mcp.useFunctionTools ? mcp.tools : null,
        useResponsesAPI: current.provider.useResponsesAPI ?? false,
        extraHeaders: effective.providerExtraHeaders,
        extraBody: effective.providerExtraBody,
      ),
      effective: effective,
      provider: current.provider,
      turnTopicId: message.topicId,
      assistantMessageId: messageId,
      assistantBlockId: continuationBlockId,
      assistantTime: now,
      views: updatedViews,
      assistantView: assistantView,
      mcp: mcp,
      leadingBlocks: existingBlocks,
    );
  }

  /// Finds the assistant reply for user message [userMessage], or null if it has
  /// none. Mirrors the original `source:'user'` lookup
  /// (`msg.role === 'assistant' && msg.askId === messageId`); falls back to the
  /// assistant view that directly follows the user message in display order for
  /// messages persisted before `askId` was recorded.
  Future<String?> _findAssistantReplyId(
    Message userMessage,
    List<ChatMessageView> views,
  ) async {
    final topicMessages = await _repo.getMessagesByTopicId(userMessage.topicId);
    for (final message in topicMessages) {
      if (message.role == MessageRole.assistant &&
          message.askId == userMessage.id) {
        return message.id;
      }
    }
    final index = views.indexWhere((view) => view.id == userMessage.id);
    if (index != -1 && index + 1 < views.length) {
      final next = views[index + 1];
      if (next.role == MessageRole.assistant) return next.id;
    }
    return null;
  }

  // ── Context-settings helpers ──────────────────────────────────────────────

  /// Reads the sidebar 上下文设置 and returns the `maxTokens` to set on the
  /// request (`null` when the user disabled the limit) and the `contextCount`
  /// (number of history messages to include).
  ({int contextCount, int? maxTokens}) _contextSettings() {
    final s = ref.read(sidebarSettingsControllerProvider);
    // Prefer ParameterSettings maxOutputTokens when enabled (unified parameter
    // system), falling back to the legacy SidebarSettings value.
    final ps = ref.read(parameterSettingsControllerProvider);
    int? maxTokens;
    if (ps.isParameterEnabled('maxOutputTokens')) {
      final v = ps.getParameterValue('maxOutputTokens');
      maxTokens = v is int ? v : (v is num ? v.toInt() : null);
    } else if (s.enableMaxOutputTokens) {
      maxTokens = s.maxOutputTokens;
    }
    return (contextCount: s.contextCount, maxTokens: maxTokens);
  }

  /// Reads the parameter settings and returns a record of fields suitable for
  /// spreading into an [LlmChatRequest] constructor. Only enabled parameters
  /// are returned; disabled ones stay `null`. Extracted to
  /// [readLlmParameterFields].
  LlmParameterFields _parameterFields() => readLlmParameterFields(ref);

  /// Extracted to [trimViewsForContext].
  static List<ChatMessageView> _trimViews(
    List<ChatMessageView> views,
    int count,
  ) => trimViewsForContext(views, count);

  /// Extracted to [filterSiblingsForContext].
  static List<ChatMessageView> _filterSiblingsForContext(
    List<ChatMessageView> views, {
    int? excludeGroupId,
  }) => filterSiblingsForContext(views, excludeGroupId: excludeGroupId);

  /// Replaces every block of [messageId] with [blocks] (in order) and stamps the
  /// message [status]. Deleting first keeps the streaming placeholder and any
  /// stale blocks from leaking into the rendered order ([_orderBlocks] appends
  /// unreferenced blocks), so the persisted set is exactly what was streamed.
  Future<void> _persistMessageBlocks({
    required String messageId,
    required MessageStatus status,
    required List<MessageBlock> blocks,
    Usage? usage,
    Metrics? metrics,
  }) => send_svc.persistMessageBlocks(
    _repo,
    messageId: messageId,
    status: status,
    blocks: blocks,
    usage: usage,
    metrics: metrics,
  );

  /// 流式检查点：只 upsert 变化的尾部块并把消息的块引用指向 [blockIds]，不删除
  /// 任何东西。已完成的块（含体积可观的工具输出）只在完成时写一次，不再随每次
  /// 检查点整体重写。
  Future<void> _checkpointMessageBlocks({
    required String messageId,
    required MessageStatus status,
    required List<MessageBlock> changedBlocks,
    required List<String> blockIds,
  }) => send_svc.checkpointMessageBlocks(
    _repo,
    messageId: messageId,
    status: status,
    changedBlocks: changedBlocks,
    blockIds: blockIds,
  );

  /// Deletes [messageId] together with its blocks and drops it from the view.
  ///
  /// Port of the toolbar 删除 action (`MessageActions.handleToolbarDeleteClick`
  /// → `onDelete`). The two-click confirmation lives in the UI; this performs
  /// the actual removal once confirmed. A no-op while a reply is streaming or
  /// when the conversation has not loaded.
  Future<void> deleteMessage(String messageId, {bool cascade = false}) async {
    final snapshot = state.value;
    if (snapshot == null || snapshot.isStreaming) return;
    // Tree-aware: by default the node's children are reparented onto its parent
    // (conversation stays connected); cascade removes the whole subtree. The
    // structure can change beyond just this row, so reload from the tree.
    await _repo.deleteMessage(messageId, cascade: cascade);
    await _turnFinisher.refreshTopicPreview();
    ref.read(chatRefreshProvider.notifier).bump();
  }

  /// Switches the displayed branch to the one whose leaf is [nodeId] (moves the
  /// topic's active leaf), then reloads. The next reply will continue from the
  /// newly-active branch. A no-op while a reply is streaming or with no topic.
  ///
  /// When [nodeId] is a multi-model sibling, this also makes it the group's
  /// `foldSelected` one, so picking a reply in the 分支管理 canvas keeps the 对比
  /// group's 折叠 selection in sync (otherwise 折叠 would still show the old model
  /// while the conversation continues from the tapped one).
  Future<void> switchToBranch(String nodeId) async {
    final snapshot = state.value;
    if (snapshot == null || snapshot.isStreaming) return;
    final topicId = _topicId;
    if (topicId == null) return;
    await _multiModel.syncFoldSelectedForGroup(topicId, nodeId);
    await _repo.setActiveNode(topicId, nodeId);
    ref.read(chatRefreshProvider.notifier).bump();
  }

  /// Switches the active branch to the one headed by [headId] (a branch sibling
  /// from the `◀ k/n ▶` switcher), descending to that branch's deepest leaf so
  /// the whole alternate path shows — not just the fork point. Follows the
  /// `foldSelected` child at each step (multi-model selected reply), else the
  /// last child chronologically. No-op while streaming.
  Future<void> switchActiveBranch(String headId) async {
    final snapshot = state.value;
    if (snapshot == null || snapshot.isStreaming) return;
    final topicId = _topicId;
    if (topicId == null) return;
    final all = await _repo.getMessagesByTopicId(topicId);
    final childrenByParent = <String, List<Message>>{};
    for (final m in all) {
      (childrenByParent[m.parentId ?? ''] ??= <Message>[]).add(m);
    }
    var leaf = headId;
    final guard = <String>{};
    while (guard.add(leaf)) {
      final children = childrenByParent[leaf];
      if (children == null || children.isEmpty) break;
      children.sort(compareMessagesChronologically);
      leaf = children
          .firstWhere(
            (c) => c.foldSelected == true,
            orElse: () => children.last,
          )
          .id;
    }
    await _repo.setActiveNode(topicId, leaf);
    ref.read(chatRefreshProvider.notifier).bump();
  }

  /// Writes [contentByBlockId] back to the message's `main_text` blocks and
  /// persists them, then reloads the affected view.
  ///
  /// Port of the toolbar 编辑 action (`MessageEditor.handleSave`): each edited
  /// `main_text` block is updated in place (content + `updatedAt`), the message
  /// `updatedAt` is bumped, and the rendered view is refreshed from storage.
  /// Blank entries and blocks that are not `main_text` are skipped. A no-op
  /// while a reply is streaming.
  Future<void> editMessageText(
    String messageId,
    Map<String, String> contentByBlockId,
  ) async {
    final snapshot = state.value;
    if (snapshot == null || snapshot.isStreaming) return;
    if (contentByBlockId.isEmpty) return;

    final now = DateTime.now();
    var changed = false;
    for (final entry in contentByBlockId.entries) {
      final trimmed = entry.value.trim();
      if (trimmed.isEmpty) continue;
      final existing = await _repo.getMessageBlock(entry.key);
      if (existing is MainTextBlock && existing.content != trimmed) {
        await _repo.saveMessageBlock(
          existing.copyWith(content: trimmed, updatedAt: now),
        );
        changed = true;
      }
    }
    if (!changed) return;

    final message = await _repo.getMessage(messageId);
    if (message == null) return;
    await _repo.saveMessage(message.copyWith(updatedAt: now));

    final reloaded = await _viewOf(message);
    final views = List<ChatMessageView>.of(snapshot.messages);
    final index = views.indexWhere((view) => view.id == messageId);
    if (index != -1) {
      views[index] = reloaded;
      _emit(views, isStreaming: false);
    }
    unawaited(_turnFinisher.refreshTopicPreview());
  }

  // --- Version history ------------------------------------------------------

  /// Manually saves the message's current content as a version (the 保存当前
  /// button). A no-op while a reply is streaming or when the content is empty.
  Future<void> createManualVersion(String messageId) async {
    final snapshot = state.value;
    if (snapshot == null || snapshot.isStreaming) return;
    final message = await _repo.getMessage(messageId);
    if (message == null) return;
    if (!await _versioning.createManualVersion(message)) return;
    await _reloadIntoState(messageId);
  }

  /// Switches the displayed content of [messageId] to version [versionId].
  /// A no-op while a reply is streaming.
  Future<void> switchToVersion(String messageId, String versionId) async {
    final snapshot = state.value;
    if (snapshot == null || snapshot.isStreaming) return;
    final message = await _repo.getMessage(messageId);
    if (message == null) return;
    if (!await _versioning.switchToVersion(message, versionId)) return;
    await _reloadIntoState(messageId);
  }

  /// Switches [messageId] back to the latest (live) content, restoring the
  /// blocks stashed when history was first opened. A no-op while streaming or
  /// when already showing the latest content.
  Future<void> switchToLatest(String messageId) async {
    final snapshot = state.value;
    if (snapshot == null || snapshot.isStreaming) return;
    final message = await _repo.getMessage(messageId);
    if (message == null) return;
    if (!await _versioning.switchToLatest(message)) return;
    await _reloadIntoState(messageId);
  }

  /// Deletes version [versionId] from [messageId] (the trash action): if the
  /// version is currently displayed the message first switches back to the
  /// latest content. A no-op while a reply is streaming.
  Future<void> deleteVersion(String messageId, String versionId) async {
    final snapshot = state.value;
    if (snapshot == null || snapshot.isStreaming) return;
    var message = await _repo.getMessage(messageId);
    if (message == null) return;

    if (message.currentVersionId == versionId) {
      await switchToLatest(messageId);
      final refreshed = await _repo.getMessage(messageId);
      if (refreshed == null) return;
      message = refreshed;
    }

    if (!await _versioning.deleteVersion(message, versionId)) return;
    await _reloadIntoState(messageId);
  }

  /// Builds the message block for a pending composer [attachment], carrying its
  /// payload inline (no disk file is written): an image becomes an `IMAGE`
  /// block (raw base64 for inline rendering), a text/file attachment a `FILE`
  /// block (a base64 data URI; text attachments stay `text/plain` so
  /// `decodeFileText` feeds them to the model).
  MessageBlock _attachmentBlock({
    required String messageId,
    required DateTime createdAt,
    required ComposerAttachment attachment,
  }) {
    if (attachment.kind == ComposerAttachmentKind.image) {
      final raw = attachment.base64Data ?? '';
      return MessageBlock.image(
        id: generateId('block'),
        messageId: messageId,
        status: MessageBlockStatus.success,
        createdAt: createdAt,
        url: '',
        mimeType: attachment.mimeType,
        base64Data: raw,
        size: attachment.size,
        file: MessageFileReference(
          id: attachment.id,
          name: attachment.name,
          originName: attachment.name,
          size: attachment.size,
          mimeType: attachment.mimeType,
          base64Data: 'data:${attachment.mimeType};base64,$raw',
        ),
      );
    }
    final isText = attachment.kind == ComposerAttachmentKind.text;
    final encoded = isText
        ? base64Encode(utf8.encode(attachment.text ?? ''))
        : (attachment.base64Data ?? '');
    final mimeType = isText ? 'text/plain' : attachment.mimeType;
    return MessageBlock.file(
      id: generateId('block'),
      messageId: messageId,
      status: MessageBlockStatus.success,
      createdAt: createdAt,
      name: attachment.name,
      url: '',
      mimeType: mimeType,
      size: attachment.size,
      file: MessageFileReference(
        id: attachment.id,
        name: attachment.name,
        originName: attachment.name,
        size: attachment.size,
        mimeType: mimeType,
        base64Data: 'data:$mimeType;base64,$encoded',
      ),
    );
  }

  /// Builds the [LlmMessage] list for [views], applying the OCR fallback when
  /// [chatModel] cannot see images: for each image-bearing turn the images are
  /// recognized by the configured OCR (vision) model and the resulting text is
  /// prepended to the turn's content (and the images dropped), so a non-vision
  /// chat model still receives the image content as text. When no OCR fallback
  /// applies the messages are built exactly as before (images sent inline).
  ///
  /// [dropEmptyAssistant] mirrors the existing
  /// `role != assistant || text.isNotEmpty` filter; pass `false` for paths that
  /// build raw history (e.g. continue-generating) and append their own turns.
  Future<List<LlmMessage>> _buildLlmMessages(
    Iterable<ChatMessageView> views, {
    required Model chatModel,
    List<AssistantRegex>? regexRules,
    bool dropEmptyAssistant = true,
    required McpMode toolMode,
  }) => _historyBuilder.buildLlmMessages(
    views,
    chatModel: chatModel,
    regexRules: regexRules,
    dropEmptyAssistant: dropEmptyAssistant,
    toolMode: toolMode,
  );

  /// The request content for [view] (main text + decoded FILE blocks, 发送期
  /// 正则 applied); extracted to [LlmHistoryBuilder.requestContent].
  String _requestContent(
    ChatMessageView view, {
    List<AssistantRegex>? regexRules,
  }) => _historyBuilder.requestContent(view, regexRules: regexRules);

  /// The current assistant's 正则规则, used to process outgoing message content.
  Future<List<AssistantRegex>?> _sendingRegexRules() async =>
      (await _repo.getAssistant(_assistantId))?.regexRules;

  /// Reloads [messageId]'s persisted view into the conversation state without a
  /// full topic reload, after a version mutation.
  Future<void> _reloadIntoState(String messageId) async {
    final snapshot = state.value;
    if (snapshot == null) return;
    final message = await _repo.getMessage(messageId);
    if (message == null) return;
    final view = await _viewOf(message);
    final views = List<ChatMessageView>.of(snapshot.messages);
    final index = views.indexWhere((v) => v.id == messageId);
    if (index == -1) return;
    views[index] = view;
    _emit(views, isStreaming: false);
  }

  /// Reloads the persisted view for [messageId] (real blocks in order) after
  /// finalize; falls back to [fallback] if the message can't be read.
  Future<ChatMessageView> _reloadView(
    String messageId,
    ChatMessageView fallback,
  ) async {
    final message = await _repo.getMessage(messageId);
    if (message == null) return fallback;
    return _viewOf(message);
  }

  /// Assembles the system prompt for a conversation turn; extracted to
  /// [SystemPromptBuilder.buildSystemPrompt].
  Future<String?> _buildSystemPrompt({
    required String modelName,
    required String modelId,
    required String providerName,
    WorldBookTurn worldBook = WorldBookTurn.none,
  }) => _systemPromptBuilder.buildSystemPrompt(
    modelName: modelName,
    modelId: modelId,
    providerName: providerName,
    worldBook: worldBook,
  );

  /// Like [_buildSystemPrompt] but reuses a pre-resolved memory section;
  /// extracted to [SystemPromptBuilder.buildSystemPromptWith].
  Future<String?> _buildSystemPromptWith(
    String? memorySection, {
    required String modelName,
    required String modelId,
    required String providerName,
    WorldBookTurn worldBook = WorldBookTurn.none,
  }) => _systemPromptBuilder.buildSystemPromptWith(
    memorySection,
    modelName: modelName,
    modelId: modelId,
    providerName: providerName,
    worldBook: worldBook,
  );

  /// Assembles the [McpSetup] for the current turn (see [buildMcpSetup]);
  /// the bound-skills lookup stays here because it needs the repository and
  /// the controller's active assistant.
  Future<McpSetup> _mcpSetup() => buildMcpSetup(
    ref,
    loadBoundSkills: () async {
      final assistant = await _repo.getAssistant(_assistantId);
      return _systemPromptBuilder.enabledSkillsFor(assistant?.skillIds);
    },
    loadGenerateImageEnabled: () async {
      final assistant = await _repo.getAssistant(_assistantId);
      return assistant?.enableGenerateImage == true;
    },
    loadGenerateVideoEnabled: () async {
      await ref.read(mcpToolsControllerProvider.notifier).hydrated;
      return ref.read(mcpToolsControllerProvider).generateVideoEnabled;
    },
  );

  /// The system prompt for a turn (tool catalogue injection + capability
  /// hints); extracted to [SystemPromptBuilder.systemFor].
  String? _systemFor(McpSetup mcp, String? base) =>
      _systemPromptBuilder.systemFor(mcp, base);

  Future<String> _ensureTopic() async {
    final existing = _topicId;
    if (existing != null) return existing;
    final now = DateTime.now();
    final topicId = generateId('topic');
    await _repo.saveTopic(
      Topic(
        id: topicId,
        assistantId: _assistantId,
        name: '新对话',
        createdAt: now,
        updatedAt: now,
      ),
    );
    if (_topicId != null && _topicId != topicId) {
      throw StateError('话题已切换，请重新发送');
    }
    final owner = _submissions.remove(null);
    if (owner != null) _submissions[topicId] = owner;
    _topicId = topicId;
    return topicId;
  }

  /// Projects a persisted [Message] into its rendered view; extracted to
  /// [MessageViewProjector.viewOf].
  Future<ChatMessageView> _viewOf(Message message) async {
    final view = await _viewProjector.viewOf(message);
    return view.copyWith(
      branchSiblingIds: await _loadBranchSiblingIds(message),
    );
  }

  /// Returns [blocks] sorted by the `message.blocks` id order (the canonical
  /// render order); any block not referenced there is appended at the end.
  List<MessageBlock> _orderBlocks(
    List<String> order,
    List<MessageBlock> blocks,
  ) => orderMessageBlocks(order, blocks);

  /// 请求准备阶段（MCP 配置、正则、世界书、记忆 / 知识库注入、系统提示词）抛异常
  /// 时的兜底。
  ///
  /// 调用方在这些步骤之前已经把话题标成「生成中」并落了占位助手消息，而这一段
  /// 没有自己的错误处理（流式阶段的在 [TurnStreamBinder.streamInto] 里）。异常
  /// 一旦逃出去，话题会一直停在生成中：[send] / [regenerate] 开头都因
  /// `isStreaming` 直接返回，输入框和所有「重新生成」都没反应，只能重启 App。
  /// 这里把占位消息落成错误消息、结束生成中状态，用户能看到错误详情并重试。
  Future<void> _failTurnBeforeStream({
    required Object error,
    required StackTrace stackTrace,
    required String topicId,
    required String assistantMessageId,
    required DateTime assistantTime,
    required List<ChatMessageView> views,
    required ChatMessageView assistantView,
    required CurrentModel current,
    required Model effective,
  }) async {
    if (error is GenerationCancelled ||
        _registry.turnToken(topicId).isCancelled) {
      try {
        await _modeContext.persistStopped(views, assistantView);
      } finally {
        _emitTurn(topicId, views, streaming: false);
      }
      return;
    }
    final chatError = ref
        .read(chatErrorCaptureProvider)
        .capture(
          error,
          stackTrace,
          phase: ChatErrorPhase.request,
          provider: current.provider,
          model: effective,
          round: 0,
        );
    var view = assistantView.copyWith(
      status: MessageStatus.error,
      errorText: chatError.message,
    );
    try {
      await _persistMessageBlocks(
        messageId: assistantMessageId,
        status: MessageStatus.error,
        blocks: [
          MessageBlock.error(
            id: generateId('block'),
            messageId: assistantMessageId,
            status: MessageBlockStatus.error,
            createdAt: assistantTime,
            updatedAt: DateTime.now(),
            content: '',
            message: chatError.message,
            error: chatError.toJson(),
          ),
        ],
      );
      view = await _reloadView(assistantMessageId, view);
    } on Object catch (_) {
      // 落库失败也必须结束「生成中」，否则就回到了要修的问题。
    }
    if (!ref.mounted) return;
    _registry.reportOutcome(topicId, BackgroundTaskOutcome.failed);
    _replace(views, view);
    _emitTurn(topicId, views, streaming: false);
  }

  void _emit(List<ChatMessageView> views, {required bool isStreaming}) {
    state = AsyncData(
      ChatState(
        messages: List<ChatMessageView>.of(views),
        isStreaming: isStreaming,
      ),
    );
    // The background keep-alive service is driven per-topic by the
    // StreamingRegistry (begin on the first streaming topic, end on the last),
    // not here, so a finished current topic doesn't stop a background one.
  }

  void _replace(List<ChatMessageView> views, ChatMessageView view) {
    final index = views.indexWhere((v) => v.id == view.id);
    if (index != -1) views[index] = view;
  }

  // --- 模式发送服务的公开入口（facade，转发到 application/modes/ 的服务） ---

  /// 多模型对比发送；见 [MultiModelSendService.sendMultiModel]。
  Future<void> sendMultiModel(
    String text,
    List<CurrentModel> models, {
    List<ComposerAttachment> attachments = const <ComposerAttachment>[],
  }) => _guardTurn(
    () => _multiModel.sendMultiModel(text, models, attachments: attachments),
  );

  /// 选中多模型组里的一条 sibling；见 [MultiModelSendService.selectSibling]。
  Future<void> selectSibling(String messageId) =>
      _multiModel.selectSibling(messageId);

  /// 切换多模型组的对比布局；见 [MultiModelSendService.setMultiModelStyle]。
  Future<void> setMultiModelStyle(
    List<String> memberIds,
    MultiModelMessageStyle style,
  ) => _multiModel.setMultiModelStyle(memberIds, style);

  /// 重试多模型组里失败的 sibling；见
  /// [MultiModelSendService.retryFailedSiblings]。
  Future<void> retryFailedSiblings(List<String> memberIds) =>
      _multiModel.retryFailedSiblings(memberIds);

  /// 删除整个多模型对比组；见 [MultiModelSendService.deleteMultiModelGroup]。
  Future<void> deleteMultiModelGroup(String askId) =>
      _multiModel.deleteMultiModelGroup(askId);

  /// AI 辩论的一次角色发言；见 [DebateSendService.sendDebateTurn]。
  Future<({String messageId, String text})?> sendDebateTurn({
    required CurrentModel current,
    required String system,
    required String prompt,
    String header = '',
    Map<String, dynamic>? metadata,
    bool toolsEnabled = false,
  }) => _debate.sendDebateTurn(
    current: current,
    system: system,
    prompt: prompt,
    header: header,
    metadata: metadata,
    toolsEnabled: toolsEnabled,
  );

  /// AI 辩论的系统通告；见 [DebateSendService.sendDebateNotice]。
  Future<void> sendDebateNotice(
    String content, {
    Map<String, dynamic>? metadata,
  }) => _debate.sendDebateNotice(content, metadata: metadata);

  /// AI 辩论的用户插话；见 [DebateSendService.sendDebateInterjection]。
  Future<void> sendDebateInterjection(String text) =>
      _debate.sendDebateInterjection(text);

  /// AI 辩论的静默一次性生成；见 [DebateSendService.generateDebateText]。
  Future<String?> generateDebateText({
    required CurrentModel current,
    required String system,
    required String prompt,
  }) => _debate.generateDebateText(
    current: current,
    system: system,
    prompt: prompt,
  );

  /// 翻译一条消息；见 [TranslateSendService.translateMessage]。
  Future<void> translateMessage(String messageId, TranslateLanguage language) =>
      _translate.translateMessage(messageId, language);
}

/// Single-message lookup over the chat controller's async state.
///
/// Lets a bubble subscribe to *its own* [ChatMessageView] with
/// `chatControllerProvider.select((a) => a.messageById(id))`. Because
/// [ChatMessageView] is a freezed value type, Riverpod's `select` dedup
/// short-circuits when an unrelated message changes, so an in-place content
/// update (streaming) rebuilds only the affected bubble — not the whole list.
extension ChatMessageLookup on AsyncValue<ChatState> {
  ChatMessageView? messageById(String id) {
    final snapshot = value;
    if (snapshot == null) return null;
    final index = _messageIndexCache[snapshot] ??= <String, ChatMessageView>{
      for (final message in snapshot.messages) message.id: message,
    };
    return index[id];
  }
}

// Freezed 每次读取 messages 都可能创建新的只读包装。以状态对象作弱键，
// 同一份快照的所有订阅者共用一张索引，旧快照仍能查到自己的正文。
final Expando<Map<String, ChatMessageView>> _messageIndexCache =
    Expando<Map<String, ChatMessageView>>();
