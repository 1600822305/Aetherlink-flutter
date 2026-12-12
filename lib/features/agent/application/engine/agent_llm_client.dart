import 'package:aetherlink_flutter/features/agent/application/engine/agent_cancellation.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/compaction/agent_microcompact.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_event.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_task.dart';
import 'package:aetherlink_flutter/shared/domain/tool_invocation.dart';

/// 模型发起的一次工具调用请求（function calling 的最小映射）。
class AgentToolCallRequest {
  const AgentToolCallRequest({
    required this.id,
    required this.name,
    required this.argsJson,
    required this.argSummary,
    this.invocation,
  });

  final ToolInvocation? invocation;

  AgentToolCallRequest copyWith({
    String? argsJson,
    ToolInvocation? invocation,
  }) => AgentToolCallRequest(
    id: id,
    name: name,
    argsJson: argsJson ?? this.argsJson,
    argSummary: argSummary,
    invocation: invocation ?? this.invocation,
  );

  final String id;
  final String name;

  /// 完整参数 JSON（落 ToolCallEvent.argsDetail）。
  final String argsJson;

  /// 单行关键参数（落 ToolCallEvent.argSummary）。
  final String argSummary;
}

/// 一轮 LLM 调用的最终结果（文本已通过 onTextDelta 流式吐出）。
class AgentLlmTurn {
  const AgentLlmTurn({
    this.text = '',
    this.toolCalls = const [],
    this.tokensUsed = 0,
    this.contextTokens = 0,
    this.finishReason = '',
  });

  final String text;
  final List<AgentToolCallRequest> toolCalls;

  /// 供应商回报的结束原因（OpenAI 风格归一）；空 = 未知。
  final String finishReason;

  /// 输出因达到 token 上限被截断：不是模型自主停止，不能据此判收尾。
  bool get truncated => finishReason == 'length';

  /// 本次调用的 token 用量（计费口径，跨轮累加进 task.tokenCount）。
  final int tokensUsed;

  /// 本次请求结束时的上下文占用（输入+输出，对比窗口上限）。0 = 未知。
  final int contextTokens;
}

/// 输出被 token 上限截断后的升配值（对标 CC max_tokens escalation）：
/// agent 请求默认不设 max_tokens（Anthropic 适配器兜底 4096），首次
/// 截断后后续轮次显式升到本值，避免续跑轮次反复截断。
const int kAgentEscalatedMaxOutputTokens = 8192;

/// 一轮调用的上下文：任务 + 事件流（压缩视图后续在引擎内做）。
/// 引擎把本轮生效的 microcompact 设置一并带给重放侧，保证同一轮
/// 引擎核算的字符量与真实进模型的视图一致（设置可配后的一致性硬点）。
class AgentLlmContext {
  const AgentLlmContext({
    required this.task,
    required this.events,
    this.microCompactEnabled = true,
    this.microCompactTriggerChars = kMicroCompactTriggerChars,
    this.contextLimitTokens = 0,
    this.escalateOutputTokens = false,
  });

  final AgentTask task;
  final List<AgentEvent> events;

  /// 本轮生效的 microcompact 开关（取自引擎 budget）。
  final bool microCompactEnabled;

  /// 本轮生效的 microcompact 触发阈值（取自引擎 budget）。
  final int microCompactTriggerChars;

  /// 模型上下文窗口（取自引擎 budget，0 = 未知）：供视图流水线
  /// 的 token 化触发判定，真实占用用 task.contextTokens。
  final int contextLimitTokens;

  /// 本次运行已发生过输出截断：请求显式把 max_tokens 升到
  /// [kAgentEscalatedMaxOutputTokens]（否则不设，由供应商默认）。
  final bool escalateOutputTokens;
}

/// LLM 调用抽象：骨架期用假实现跑通状态机，接真实现时经 app/di
/// 复用 provider 层流式调用（初稿 §5.2 系统提示组装也在真实现里做）。
abstract class AgentLlmClient {
  /// [onToolCallDelta]：工具调用参数仍在流式生成时逐段回调（[argsTextSoFar]
  /// 可能是不完整 JSON），供 UI 边生成边渲染；[streamKey] 是该调用在本轮
  /// 流里的稳定 key。[onToolCall]：参数一流完就回调（不等整轮结束），
  /// [streamKey] 与此前 delta 相同以便复用同一事件。实现必须 await
  /// 回调再继续消费流。
  Future<AgentLlmTurn> completeTurn(
    AgentLlmContext context, {
    void Function(String textSoFar)? onTextDelta,
    void Function(String reasoningSoFar)? onReasoningDelta,
    Future<void> Function(
      String streamKey,
      String? toolName,
      String argsTextSoFar,
    )?
    onToolCallDelta,
    Future<void> Function(AgentToolCallRequest call, String? streamKey)?
    onToolCall,
    AgentCancellationToken? cancel,
  });

  /// 上下文压缩（设计初稿 §5.3）：把一段较早的事件压缩成一条摘要文本，
  /// 供 CompactionEvent 在后续重放中替代被覆盖区间。非流式、不带工具。
  /// [customInstructions]：手动压缩的用户关注点（升级计划 ⑦，对标
  /// CC `/compact <说明>`），并入摘要提示词。
  Future<String> summarizeForCompaction(
    AgentTask task,
    List<AgentEvent> events, {
    String? customInstructions,
  });
}
