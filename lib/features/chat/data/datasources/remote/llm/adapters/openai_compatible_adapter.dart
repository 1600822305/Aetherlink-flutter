import 'dart:convert';

import 'package:aetherlink_flutter/core/error/failure.dart';
import 'package:aetherlink_flutter/core/error/network_error_mapper.dart';
import 'package:aetherlink_flutter/core/network/sse_decoder.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_role.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/usage.dart';
import 'package:aetherlink_flutter/features/chat/data/datasources/remote/llm/adapters/llm_cancel_bridge.dart';
import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_cancel_token.dart';
import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_chat_request.dart';
import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_gateway.dart';
import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_message.dart';
import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_stream_chunk.dart';
import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_tool_call.dart';
import 'package:aetherlink_flutter/features/chat/data/datasources/remote/llm/adapters/openai_reasoning_params.dart';
import 'package:aetherlink_flutter/shared/utils/api_host.dart';
import 'package:dio/dio.dart';

/// Speaks the OpenAI Chat Completions wire protocol: `POST /chat/completions`
/// with `stream: true`, an SSE body of `data: {json}` chunks terminated by
/// `data: [DONE]`.
///
/// When [LlmChatRequest.useResponsesAPI] is set it instead speaks OpenAI's
/// `/responses` protocol (typed `input` items + `response.*` stream events);
/// see [_streamResponses].
///
/// One adapter serves every OpenAI-compatible vendor (OpenAI, DashScope, Grok,
/// DeepSeek, Moonshot, OpenRouter, Ollama, …); they vary only by
/// [Model.baseUrl] / model id / params and ride on [LlmChatRequest.extraBody]
/// — no per-vendor subclasses (ADR-0006). Self-contained: it builds its own
/// body, sets its own auth header and parses its own event schema.
class OpenAiCompatibleAdapter implements LlmGateway {
  const OpenAiCompatibleAdapter(this._dio);

  final Dio _dio;

  @override
  Stream<LlmStreamChunk> streamChat(
    LlmChatRequest request, {
    LlmCancelToken? cancelToken,
  }) async* {
    if (request.useResponsesAPI) {
      yield* _streamResponses(request, cancelToken: cancelToken);
      return;
    }

    final model = request.model;

    final messages = <Map<String, dynamic>>[
      if (request.system != null) {'role': 'system', 'content': request.system},
      for (final m in request.messages) _toWireMessage(m),
    ];

    final tools = request.tools;
    final body = <String, dynamic>{
      'model': model.id,
      'messages': messages,
      'stream': request.stream,
      'stream_options': {'include_usage': true},
      if (request.temperature != null) 'temperature': request.temperature,
      if (request.maxTokens != null) 'max_tokens': request.maxTokens,
      if (request.topP != null) 'top_p': request.topP,
      if (request.frequencyPenalty != null)
        'frequency_penalty': request.frequencyPenalty,
      if (request.presencePenalty != null)
        'presence_penalty': request.presencePenalty,
      if (request.seed != null) 'seed': request.seed,
      if (request.stopSequences != null && request.stopSequences!.isNotEmpty)
        'stop': request.stopSequences,
      if (request.responseFormat != null && request.responseFormat != 'text')
        'response_format': {
          'type': request.responseFormat == 'json'
              ? 'json_object'
              : request.responseFormat,
        },
      if (request.logprobs != null) 'logprobs': request.logprobs,
      if (request.user != null && request.user!.isNotEmpty)
        'user': request.user,
      ...openAiReasoningBodyParams(request),
      if (request.parallelToolCalls != null)
        'parallel_tool_calls': request.parallelToolCalls,
      if (tools != null && tools.isNotEmpty)
        'tools': [
          for (final t in tools)
            {
              'type': 'function',
              'function': {
                'name': t.name,
                'description': t.description,
                'parameters': t.inputSchema,
              },
            },
        ],
      ...?request.customParameters,
      ...?request.extraBody,
    };

    final headers = <String, dynamic>{
      'Authorization': 'Bearer ${model.apiKey ?? ''}',
      ...?model.extraHeaders,
      ...?request.extraHeaders,
    };

    final byteStream = await _openStream(
      _chatCompletionsUrl(model.baseUrl),
      headers: headers,
      body: body,
      cancelToken: cancelToken,
    );

    Usage? usage;
    String? finishReason;
    // Streaming `tool_calls` arrive split across deltas keyed by `index`; merge
    // each call's id/name (sent once) and arguments (concatenated char-by-char)
    // before emitting one event per call after the stream ends.
    final toolCalls = <int, _ToolCallBuilder>{};

    await for (final event in decodeSse(byteStream)) {
      final data = event.data;
      if (data.isEmpty) continue;
      if (data == '[DONE]') break;

      final json = _tryDecodeFrame(data);
      if (json == null) continue;

      // 兼容网关（OpenRouter、one-api 中转等）在限流/欠费/上游 5xx 时会返回
      // HTTP 200 + `data: {"error":{...}}`；不抛出的话回复会以空白"完成"。
      final error = json['error'];
      if (error != null) throw _streamFailure(error);

      final choices = json['choices'] as List<dynamic>?;
      if (choices != null && choices.isNotEmpty) {
        final choice = choices.first as Map<String, dynamic>;
        final delta = choice['delta'] as Map<String, dynamic>?;
        if (delta != null) {
          final reasoning = delta['reasoning_content'] ?? delta['reasoning'];
          if (reasoning is String && reasoning.isNotEmpty) {
            yield LlmStreamChunk.reasoningDelta(reasoning);
          }
          final content = _extractOpenAiTextDelta(delta);
          if (content.isNotEmpty) {
            yield LlmStreamChunk.textDelta(content);
          }
          final calls = delta['tool_calls'];
          if (calls is List) {
            for (final index in _accumulateToolCalls(toolCalls, calls)) {
              final b = toolCalls[index]!;
              yield LlmStreamChunk.toolCallDelta(
                key: 'cc-$index',
                id: b.id.isEmpty ? null : b.id,
                name: b.name.isEmpty ? null : b.name,
                argsTextSoFar: b.arguments.toString(),
              );
            }
          }
        } else {
          // No `delta` in this chunk. Some compatible gateways instead send a
          // non-stream-shaped `message` object (or content parts), or a legacy
          // `text` field. Treat these as fallbacks so those responses do not
          // finalize as blank. Only used when `delta` is absent so a single
          // chunk never double-counts the same text / tool-call fragments.
          final message = choice['message'];
          if (message is Map<String, dynamic>) {
            final reasoning =
                message['reasoning_content'] ?? message['reasoning'];
            if (reasoning is String && reasoning.isNotEmpty) {
              yield LlmStreamChunk.reasoningDelta(reasoning);
            }
            final content = _extractTextContent(message['content']);
            if (content.isNotEmpty) yield LlmStreamChunk.textDelta(content);
            final calls = message['tool_calls'];
            if (calls is List) _accumulateToolCalls(toolCalls, calls);
          } else {
            final text = choice['text'];
            if (text is String && text.isNotEmpty) {
              yield LlmStreamChunk.textDelta(text);
            }
          }
        }

        final reason = choice['finish_reason'];
        if (reason is String) finishReason = reason;
      }

      final u = json['usage'];
      if (u is Map<String, dynamic>) {
        usage = Usage(
          promptTokens: (u['prompt_tokens'] as num?)?.toInt() ?? 0,
          completionTokens: (u['completion_tokens'] as num?)?.toInt() ?? 0,
          totalTokens: (u['total_tokens'] as num?)?.toInt() ?? 0,
          cachedTokens: _cachedPromptTokens(u),
        );
        // finish_reason 后还可能单独回 usage。两者到齐后不必再等中转关闭连接。
        if (finishReason == 'tool_calls' && toolCalls.isNotEmpty) break;
      }
    }

    for (final index in toolCalls.keys.toList()..sort()) {
      final call = toolCalls[index]!;
      if (call.name.isEmpty) continue;
      yield LlmStreamChunk.toolCall(
        LlmToolCall(
          id: call.id,
          name: call.name,
          arguments: call.arguments.toString(),
        ),
      );
    }

    yield LlmStreamChunk.done(usage: usage, finishReason: finishReason);
  }

  /// Streams a chat turn over OpenAI's `/responses` endpoint.
  ///
  /// Differs from Chat Completions in three places: messages become typed
  /// `input` items (`_toResponsesInput`), the body uses `instructions` /
  /// `max_output_tokens` / flat function `tools`, and the SSE carries
  /// `response.*` event objects (`{type, ...}`) rather than `choices[].delta`.
  /// Text/reasoning deltas map straight through; `function_call` items are
  /// accumulated across `output_item.added` → `function_call_arguments.delta`
  /// → `output_item.done` and emitted once each, mirroring the
  /// Chat-Completions tool-call merge.
  Stream<LlmStreamChunk> _streamResponses(
    LlmChatRequest request, {
    LlmCancelToken? cancelToken,
  }) async* {
    final model = request.model;

    final input = <Map<String, dynamic>>[
      for (final m in request.messages) ..._toResponsesInput(m),
    ];

    final tools = request.tools;
    final hasTools = tools != null && tools.isNotEmpty;
    final system = request.system;
    final body = <String, dynamic>{
      'model': model.id,
      'input': input,
      'stream': request.stream,
      if (system != null && system.isNotEmpty) 'instructions': system,
      if (request.temperature != null) 'temperature': request.temperature,
      if (request.topP != null) 'top_p': request.topP,
      if (request.maxTokens != null) 'max_output_tokens': request.maxTokens,
      if (request.frequencyPenalty != null)
        'frequency_penalty': request.frequencyPenalty,
      if (request.presencePenalty != null)
        'presence_penalty': request.presencePenalty,
      if (request.reasoningEffort != null &&
          request.reasoningEffort != 'off' &&
          request.reasoningEffort != 'default')
        'reasoning_effort': request.reasoningEffort,
      if (hasTools) ...{
        'tools': [
          for (final t in tools)
            {
              'type': 'function',
              'name': t.name,
              'description': t.description,
              'parameters': t.inputSchema,
            },
        ],
        'tool_choice': 'auto',
        'parallel_tool_calls': true,
      },
      ...?request.extraBody,
    };

    final headers = <String, dynamic>{
      'Authorization': 'Bearer ${model.apiKey ?? ''}',
      ...?model.extraHeaders,
      ...?request.extraHeaders,
    };

    final byteStream = await _openStream(
      _responsesUrl(model.baseUrl),
      headers: headers,
      body: body,
      cancelToken: cancelToken,
    );

    Usage? usage;
    String? finishReason;
    var emittedText = false;
    // function_call items keyed by their `output_index` (one entry per parallel
    // call), accumulating call_id + name + arguments across the stream.
    final toolCalls = <String, _ToolCallBuilder>{};

    await for (final event in decodeSse(byteStream)) {
      final data = event.data;
      if (data.isEmpty) continue;
      if (data == '[DONE]') break;

      final json = _tryDecodeFrame(data);
      if (json == null) continue;

      switch (json['type']) {
        // 失败以流事件而非非 2xx 返回：不抛出则回复以空白"完成"。
        case 'response.failed':
          final response = json['response'];
          throw _streamFailure(
            (response is Map<String, dynamic> ? response['error'] : null) ??
                json,
          );
        case 'response.error':
        case 'error':
          throw _streamFailure(json['error'] ?? json);
        case 'response.output_text.delta':
          final delta = json['delta'];
          if (delta is String && delta.isNotEmpty) {
            emittedText = true;
            yield LlmStreamChunk.textDelta(delta);
          }
        case 'response.reasoning.delta':
        case 'response.reasoning_text.delta':
        case 'response.reasoning_summary_text.delta':
          final delta = json['delta'];
          if (delta is String && delta.isNotEmpty) {
            yield LlmStreamChunk.reasoningDelta(delta);
          }
        case 'response.output_item.added':
          _responsesItemBoundary(toolCalls, json);
        case 'response.function_call_arguments.delta':
          final delta = json['delta'];
          if (delta is String) {
            final key = _responsesItemKey(json);
            final b = toolCalls.putIfAbsent(key, _ToolCallBuilder.new)
              ..arguments.write(delta);
            yield LlmStreamChunk.toolCallDelta(
              key: 'resp-$key',
              id: b.id.isEmpty ? null : b.id,
              name: b.name.isEmpty ? null : b.name,
              argsTextSoFar: b.arguments.toString(),
            );
          }
        case 'response.function_call_arguments.done':
          final args = json['arguments'];
          if (args is String) {
            final builder = toolCalls.putIfAbsent(
              _responsesItemKey(json),
              _ToolCallBuilder.new,
            );
            builder.arguments
              ..clear()
              ..write(args);
          }
        case 'response.output_item.done':
          _responsesItemBoundary(toolCalls, json);
        case 'response.function_call.delta':
          _responsesInlineFunctionCall(toolCalls, json, replaceArgs: false);
        case 'response.function_call.done':
          _responsesInlineFunctionCall(toolCalls, json, replaceArgs: true);
        case 'response.completed':
          final response = json['response'];
          if (response is Map<String, dynamic>) {
            usage = _responsesUsage(response['usage']) ?? usage;
            if (!emittedText) {
              final content = _extractResponsesOutputText(response);
              if (content.isNotEmpty) {
                emittedText = true;
                yield LlmStreamChunk.textDelta(content);
              }
            }
          }
          finishReason ??= 'stop';
      }

      // Some gateways attach usage at the top level of any event.
      usage = _responsesUsage(json['usage']) ?? usage;
      if (json['type'] == 'response.completed') break;
    }

    for (final key in toolCalls.keys.toList()..sort()) {
      final call = toolCalls[key]!;
      if (call.name.isEmpty) continue;
      yield LlmStreamChunk.toolCall(
        LlmToolCall(
          id: call.id,
          name: call.name,
          arguments: call.arguments.toString(),
        ),
      );
    }

    yield LlmStreamChunk.done(usage: usage, finishReason: finishReason);
  }

  Future<Stream<List<int>>> _openStream(
    String url, {
    required Map<String, dynamic> headers,
    required Map<String, dynamic> body,
    LlmCancelToken? cancelToken,
  }) async {
    final dioToken = bindLlmCancelToken(cancelToken);
    try {
      final response = await _dio.post<ResponseBody>(
        url,
        data: body,
        options: Options(responseType: ResponseType.stream, headers: headers),
        cancelToken: dioToken,
      );
      return response.data!.stream;
    } on DioException catch (e) {
      throw await networkFailureFromStreamingDio(e);
    }
  }

  /// Decodes one SSE data payload, returning null for non-JSON keep-alive
  /// frames (e.g. `data: ping`) or non-object JSON so the caller can skip them.
  static Map<String, dynamic>? _tryDecodeFrame(String data) {
    try {
      final decoded = jsonDecode(data);
      return decoded is Map<String, dynamic> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  /// Builds a [NetworkFailure] from an in-stream error payload — the object
  /// under a top-level `error` key or carried by a `response.failed` event.
  static NetworkFailure _streamFailure(Object? error) {
    if (error is Map) {
      final message = error['message'];
      final code = error['code'] ?? error['type'];
      final detail = [
        if (code != null && '$code'.isNotEmpty) '$code',
        if (message is String && message.isNotEmpty) message,
      ].join(': ');
      if (detail.isNotEmpty) {
        return NetworkFailure('Provider stream error — $detail');
      }
    }
    return NetworkFailure('Provider stream error — $error');
  }

  /// Translates an [LlmMessage] into an OpenAI wire message. A tool-result turn
  /// ([LlmMessage.toolCallId] set) becomes `role:'tool'` linked by
  /// `tool_call_id`; an assistant turn carrying [LlmMessage.toolCalls] replays
  /// them as a `tool_calls` array (with `content` null when the model emitted
  /// no text); everything else is a plain chat message.
  static Map<String, dynamic> _toWireMessage(LlmMessage m) {
    final toolCallId = m.toolCallId;
    if (toolCallId != null) {
      return {'role': 'tool', 'tool_call_id': toolCallId, 'content': m.content};
    }
    final calls = m.toolCalls;
    if (calls != null && calls.isNotEmpty) {
      return {
        'role': 'assistant',
        'content': m.content.isEmpty ? null : m.content,
        'tool_calls': [
          for (final c in calls)
            {
              'id': c.id,
              'type': 'function',
              'function': {'name': c.name, 'arguments': c.arguments},
            },
        ],
      };
    }
    final images = m.images;
    if (images != null && images.isNotEmpty) {
      return {
        'role': _roleValue(m.role),
        'content': [
          if (m.content.isNotEmpty) {'type': 'text', 'text': m.content},
          for (final image in images)
            {
              'type': 'image_url',
              'image_url': {
                'url': 'data:${image.mimeType};base64,${image.base64Data}',
              },
            },
        ],
      };
    }
    return {'role': _roleValue(m.role), 'content': m.content};
  }

  /// Translates an [LlmMessage] into one or more `/responses` `input` items.
  ///
  /// A tool-result turn ([LlmMessage.toolCallId] set) becomes a
  /// `function_call_output` item linked by `call_id`; an assistant turn
  /// carrying [LlmMessage.toolCalls] emits one typed `function_call` item per
  /// call (plus an `assistant` message when it also has text). Plain turns map
  /// to a role message — assistant as a string, user/system as an
  /// `input_text` content part (a stray system turn is folded to `user`, since
  /// the real system prompt rides in `instructions`).
  static List<Map<String, dynamic>> _toResponsesInput(LlmMessage m) {
    final toolCallId = m.toolCallId;
    if (toolCallId != null) {
      return [
        {
          'type': 'function_call_output',
          'call_id': toolCallId,
          'output': m.content,
        },
      ];
    }
    final calls = m.toolCalls;
    if (calls != null && calls.isNotEmpty) {
      return [
        if (m.content.isNotEmpty) {'role': 'assistant', 'content': m.content},
        for (final c in calls)
          {
            'type': 'function_call',
            'call_id': c.id,
            'name': c.name,
            'arguments': c.arguments,
          },
      ];
    }
    if (m.role == MessageRole.assistant) {
      return [
        {'role': 'assistant', 'content': m.content},
      ];
    }
    return [
      {
        'role': 'user',
        'content': [
          {'type': 'input_text', 'text': m.content},
          for (final image in m.images ?? const [])
            {
              'type': 'input_image',
              'image_url': 'data:${image.mimeType};base64,${image.base64Data}',
            },
        ],
      },
    ];
  }

  /// Stable per-call key for a `/responses` function-call event, preferring the
  /// `output_index` (shared by `output_item.*` and `function_call_arguments.*`)
  /// and falling back to the item id.
  static String _responsesItemKey(Map<String, dynamic> json) {
    final outputIndex = json['output_index'];
    if (outputIndex is num) return 'idx:${outputIndex.toInt()}';
    final item = json['item'];
    final itemId =
        json['item_id'] ?? (item is Map<String, dynamic> ? item['id'] : null);
    if (itemId is String && itemId.isNotEmpty) return 'item:$itemId';
    return 'idx:0';
  }

  /// Folds a `response.output_item.{added,done}` event into [acc] when its item
  /// is a `function_call` (capturing call_id / name / arguments).
  static void _responsesItemBoundary(
    Map<String, _ToolCallBuilder> acc,
    Map<String, dynamic> json,
  ) {
    final item = json['item'];
    if (item is! Map<String, dynamic> || item['type'] != 'function_call') {
      return;
    }
    final builder = acc.putIfAbsent(
      _responsesItemKey(json),
      _ToolCallBuilder.new,
    );
    final callId = item['call_id'] ?? item['id'];
    if (callId is String && callId.isNotEmpty) builder.id = callId;
    final name = item['name'];
    if (name is String && name.isNotEmpty) builder.name = name;
    final args = item['arguments'];
    if (args is String && args.isNotEmpty) {
      builder.arguments
        ..clear()
        ..write(args);
    }
  }

  /// Folds the non-standard `response.function_call.{delta,done}` variant (a
  /// bare `function_call` object) into [acc]. [replaceArgs] overwrites the
  /// accumulated arguments with the complete value carried by the `done` event.
  static void _responsesInlineFunctionCall(
    Map<String, _ToolCallBuilder> acc,
    Map<String, dynamic> json, {
    required bool replaceArgs,
  }) {
    final fc = json['function_call'];
    if (fc is! Map<String, dynamic>) return;
    final builder = acc.putIfAbsent(
      _responsesItemKey(json),
      _ToolCallBuilder.new,
    );
    final callId = fc['call_id'] ?? fc['id'];
    if (callId is String && callId.isNotEmpty) builder.id = callId;
    final name = fc['name'];
    if (name is String && name.isNotEmpty) builder.name = name;
    final args = fc['arguments'];
    if (args is String && args.isNotEmpty) {
      if (replaceArgs) builder.arguments.clear();
      builder.arguments.write(args);
    }
  }

  /// Parses a `/responses` usage block (`input_tokens` / `output_tokens` /
  /// `total_tokens`) into [Usage], or null if absent.
  static Usage? _responsesUsage(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final details = raw['input_tokens_details'];
    return Usage(
      promptTokens: (raw['input_tokens'] as num?)?.toInt() ?? 0,
      completionTokens: (raw['output_tokens'] as num?)?.toInt() ?? 0,
      totalTokens: (raw['total_tokens'] as num?)?.toInt() ?? 0,
      cachedTokens: details is Map<String, dynamic>
          ? (details['cached_tokens'] as num?)?.toInt()
          : null,
    );
  }

  /// Prompt tokens served from the provider's cache: OpenAI-style
  /// `prompt_tokens_details.cached_tokens`, with DeepSeek's flat
  /// `prompt_cache_hit_tokens` as fallback.
  static int? _cachedPromptTokens(Map<String, dynamic> usage) {
    final details = usage['prompt_tokens_details'];
    if (details is Map<String, dynamic>) {
      final cached = (details['cached_tokens'] as num?)?.toInt();
      if (cached != null) return cached;
    }
    return (usage['prompt_cache_hit_tokens'] as num?)?.toInt();
  }

  /// Extracts assistant text from the shapes returned by OpenAI-compatible
  /// stream deltas. Besides the common string value, a few vendors send
  /// content parts such as `{type:"text", text:"..."}`.
  static String _extractOpenAiTextDelta(Map<String, dynamic>? delta) {
    if (delta == null) return '';
    if (delta['type'] == 'response.audio.delta') return '';
    return _extractTextContent(delta['content']);
  }

  /// Extracts text from string content, content-part arrays, or a single
  /// content-part map. This intentionally ignores image/audio/tool parts.
  static String _extractTextContent(Object? raw) {
    if (raw is String) return raw;
    if (raw is List) {
      final buffer = StringBuffer();
      for (final item in raw) {
        final text = _extractTextContent(item);
        if (text.isNotEmpty) buffer.write(text);
      }
      return buffer.toString();
    }
    if (raw is Map) {
      final type = (raw['type'] ?? '').toString();
      if (!_isTextContentType(type)) return '';
      final text = raw['text'] ?? raw['delta'];
      if (text is String) return text;
      final content = raw['content'];
      if (content != null) return _extractTextContent(content);
    }
    return '';
  }

  static bool _isTextContentType(String type) =>
      type.isEmpty ||
      type == 'text' ||
      type == 'output_text' ||
      type == 'input_text';

  /// Extracts the final text from a `/responses` completion event. Some
  /// gateways only send the completed response object and never emit
  /// `response.output_text.delta`, so this is a last-resort fallback.
  static String _extractResponsesOutputText(Object? raw) {
    if (raw is List) {
      final buffer = StringBuffer();
      for (final item in raw) {
        final text = _extractResponsesOutputText(item);
        if (text.isNotEmpty) buffer.write(text);
      }
      return buffer.toString();
    }
    if (raw is! Map) return '';

    final outputText = raw['output_text'];
    if (outputText is String && outputText.isNotEmpty) return outputText;

    final type = (raw['type'] ?? '').toString();
    if (type == 'output_text') return _extractTextContent(raw);
    if (type == 'message' || type.isEmpty) {
      final content = _extractTextContent(raw['content']);
      if (content.isNotEmpty) return content;
    }

    return _extractResponsesOutputText(raw['output']);
  }

  /// Merges one delta's `tool_calls` fragments into [acc] by their `index`.
  /// Returns the indices touched by this delta (for live progress events).
  static List<int> _accumulateToolCalls(
    Map<int, _ToolCallBuilder> acc,
    List<dynamic> calls,
  ) {
    final touched = <int>[];
    for (final raw in calls) {
      if (raw is! Map<String, dynamic>) continue;
      final index = (raw['index'] as num?)?.toInt() ?? 0;
      touched.add(index);
      final builder = acc.putIfAbsent(index, _ToolCallBuilder.new);
      final id = raw['id'];
      if (id is String && id.isNotEmpty) builder.id = id;
      final fn = raw['function'];
      if (fn is Map<String, dynamic>) {
        final name = fn['name'];
        if (name is String && name.isNotEmpty) builder.name = name;
        final args = fn['arguments'];
        if (args is String) builder.arguments.write(args);
      }
    }
    return touched;
  }

  static String _roleValue(MessageRole role) => switch (role) {
    MessageRole.user => 'user',
    MessageRole.assistant => 'assistant',
    MessageRole.system => 'system',
    // 虚拟根是消息树的结构性哨兵，会被读取路径过滤、不应进入 LLM 请求；
    // 这里仅为穷尽性做防御性映射。
    MessageRole.root => 'system',
  };

  // Normalizes the stored host to a base that carries the API version, mirroring
  // Cherry Studio's `formatApiHost`: a bare `https://host` gains `/v1`, a host
  // already carrying a version (`/v1`, `/v3`, …) is left as-is, and a trailing
  // `#` is the escape hatch (exact base, no `/v1`). Empty/degenerate input falls
  // back to the OpenAI default.
  static String _apiBase(String? baseUrl) {
    final base = formatApiHost(baseUrl);
    return base.isEmpty ? 'https://api.openai.com/v1' : base;
  }

  static String _chatCompletionsUrl(String? baseUrl) =>
      '${_apiBase(baseUrl)}/chat/completions';

  static String _responsesUrl(String? baseUrl) =>
      '${_apiBase(baseUrl)}/responses';
}

/// Mutable scratch for merging a single streamed OpenAI `tool_calls[index]`
/// across deltas (id + name sent once, arguments concatenated).
class _ToolCallBuilder {
  String id = '';
  String name = '';
  final StringBuffer arguments = StringBuffer();
}
