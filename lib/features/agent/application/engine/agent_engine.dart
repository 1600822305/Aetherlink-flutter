import 'dart:math';

import 'package:aetherlink_flutter/features/agent/application/engine/agent_budget.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/agent_cancellation.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/agent_event_store.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/agent_llm_client.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/agent_subagent.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/agent_subagent_batch.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/agent_tool_executor.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/agent_live_text.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/agent_tool_stream.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/approval_gate.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/compaction/agent_context_overflow.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/compaction/agent_manual_compaction.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/loop/compaction_coordinator.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/loop/control_tool_flow.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/loop/control_tool_parsing.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/loop/finish_guards.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/loop/finish_result_streamer.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/loop/interrupted_backfill.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/loop/plan_approval_flow.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/loop/streaming_event_writer.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/loop/streaming_tool_runner.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/loop/task_transition.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/loop/turn_stream_binder.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_models.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_event.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_task.dart';

/// 任务写回抽象：引擎每次状态/统计变更都经这里落库并同步 UI 态。
abstract class AgentTaskGateway {
  Future<void> save(AgentTask task);
}

/// agent 专属控制工具（初稿 §5.4）：引擎内部处理，不进 executor。
const String kToolUpdatePlan = 'update_plan';
const String kToolAskUser = 'ask_user';
const String kToolAttemptCompletion = 'attempt_completion';

/// 计划模式控制工具（对标 CC EnterPlanMode/ExitPlanMode）：引擎内部处理，
/// 模式落库后回到循环顶部继续跑——工具目录/系统提示由 LLM 客户端
/// 每轮按任务当前模式解析，切换无需重启运行。
const String kToolEnterPlanMode = 'enter_plan_mode';
const String kToolExitPlanMode = 'exit_plan_mode';

/// exit_plan_mode 被用户拒绝时的回填前缀（对标 CC PLAN_REJECTION_PREFIX）。
const String kPlanRejectionPrefix =
    '用户拒绝了该方案，选择继续留在计划模式。不要开始实现，根据以下反馈修订方案后'
    '重新提交 exit_plan_mode：';

/// 循环内核（循环设计稿 §3.1/§3.2）：纯编排，依赖全部注入。
/// 每步先落事件再继续（杀进程可恢复）；状态迁移全部出 StatusChangeEvent。
class AgentEngine {
  AgentEngine({
    required this.llm,
    required this.tools,
    required this.approval,
    required this.store,
    required this.gateway,
    required this.budget,
    this.subagents,
    this.toolStream,
    this.liveText,
    this.stopGuard,
    this.hookStopSignal,
    this.onTurnStart,
    this.onTurnEnd,
    this.onTaskEnd,
    this.onTaskFailed,
    this.onNotification,
    this.onPreCompact,
    this.onPostCompact,
    this.onCompactionFailed,
    this.manualCompactSignal,
    this.beforeMutatingTool,
  });

  final AgentLlmClient llm;
  final AgentToolExecutor tools;
  final ApprovalGate approval;
  final AgentEventStore store;
  final AgentTaskGateway gateway;
  final AgentBudget budget;

  /// 子代理启动器；null = 本层不支持派生（子代理自身不可再嵌套）。
  final AgentSubagentLauncher? subagents;

  /// 工具参数流式生成的实时通道（纯内存）；null = 不做实时预览。
  final AgentToolStreamSink? toolStream;

  /// 流式思考 / 正文的实时通道（纯内存）；null = UI 靠落库刷新。
  final AgentLiveTextSink? liveText;

  /// 收尾校验（stop hook）：返回 null 放行收尾；返回原因则阻止本次
  /// 收尾，原因以用户消息回填继续跑。每次运行最多阻止一次
  /// （防 hook 永远不满意导致死循环）。
  final Future<String?> Function()? stopGuard;

  /// hook 的任务终止信号（stdout JSON `{"continue":false}`，对标
  /// Claude Code）：返回非 null（stopReason）即在安全点终止整个
  /// 任务，stopReason 展示给用户；调用即消费（取后清除）。
  final String? Function()? hookStopSignal;

  /// 每轮开始（LLM 调用前）/ 每轮结束（本轮工具全部执行完）的
  /// 生命周期回调（turnStart/turnEnd hooks）：同步触发、不等待、
  /// 不阻断循环。
  final void Function()? onTurnStart;
  final void Function()? onTurnEnd;

  /// 任务正常结束（转 done）后的生命周期回调（taskEnd hooks）：
  /// 同步触发、不等待、不阻断。
  final void Function()? onTaskEnd;

  /// 任务异常失败（转 failed）后的生命周期回调（taskFailed hooks，
  /// 对标 CC StopFailure）：同步触发、不等待、不阻断，错误文本随回调传出。
  final void Function(String error)? onTaskFailed;

  /// 需要用户注意的时刻（notification hooks，对标 CC
  /// Notification）：审批挂起（type=approval）/ ask_user 等待
  /// （type=question）时同步触发、不等待、不阻断。
  final void Function(String message, String type)? onNotification;

  /// 上下文压缩前 / 后的回调（preCompact / postCompact hooks，
  /// 对标 CC）：同步触发、不等待、不阻断；postCompact 带压缩摘要。
  final void Function()? onPreCompact;
  final void Function(String summary)? onPostCompact;

  /// 压缩失败（onPreCompact 已触发但摘要未落库）时回调：调用方据此
  /// 清理「压缩中」实况 UI，避免失败后状态行挂死到任务结束。
  final void Function()? onCompactionFailed;

  /// 手动压缩信号（升级计划 ⑤，对标 CC /compact）：返回非空请求即在
  /// 下一个安全点强制压缩一次（忽略触发阈值与熔断，仍走 keep 规则），
  /// 请求可携带用户关注点（升级计划 ⑦）；调用即消费（取后清除）。
  final ManualCompactRequest? Function()? manualCompactSignal;

  /// 执行会改动本地工作区文件的工具之前触发的检查点闸门（按 [ToolCheckpointScope]
  /// 按需单仓或全仓补拍快照；非工作区工具与只读工具不触发）。
  final Future<void> Function(
    AgentToolCallRequest call,
    ToolCheckpointScope scope,
  )?
  beforeMutatingTool;

  /// 收尾防线（正文缺失拦截 + stop hook），状态随引擎实例生灭。
  late final FinishGuards _guards = FinishGuards(stopGuard: stopGuard);

  /// 输出被 token 上限截断时的自动续跑次数（对齐聊天侧
  /// _kMaxAutoContinues）：有界，防每轮都截断的死循环。
  static const int _kMaxLengthContinues = 3;
  int _lengthContinues = 0;

  /// 首次截断后置位：后续轮次请求显式升配 max_tokens（对标 CC
  /// max_tokens escalation），避免续跑轮次在同一上限反复截断。
  bool _outputTokensEscalated = false;

  /// 连续「未调用工具」的回复次数（对标 Cline consecutiveMistakeLimit，
  /// 含空回复）：调用过工具即归零；超过上限暂停交给用户。
  static const int _kMaxNoToolMistakes = 3;
  int _noToolMistakes = 0;

  /// 上下文超限恢复第一级（对标 CC collapse drain）：不调 LLM，把重放
  /// 视图的 microcompact 阈值降到 drain 档强制折叠更多旧工具输出后重试；
  /// 生效后本次运行保持 drain 档（上下文已贴近上限，回档只会再超）。
  bool _overflowDrainAttempted = false;

  /// 反应式压缩（升级计划 ⑧，对标 CC hasAttemptedReactiveCompact）：
  /// 每次运行只兜底一次，压缩后重试仍超限则直接报错（防死循环）。
  bool _reactiveCompactAttempted = false;

  /// 压缩协调器：触发/预警/熔断/摘要落库，状态随引擎实例生灭。
  late final CompactionCoordinator _compaction = CompactionCoordinator(
    llm: llm,
    store: store,
    budget: budget,
    onNotification: onNotification,
    onPreCompact: onPreCompact,
    onPostCompact: onPostCompact,
    onCompactionFailed: onCompactionFailed,
    manualCompactSignal: manualCompactSignal,
  );

  Future<void> run(AgentTask task, AgentCancellationToken cancel) async {
    final tx = TaskTransitions(store: store, gateway: gateway, initial: task);
    final planApproval = PlanApprovalFlow(
      approval: approval,
      budget: budget,
      tx: tx,
      onNotification: onNotification,
    );
    final controlFlow = ControlToolFlow(
      store: store,
      budget: budget,
      tx: tx,
      guards: _guards,
      onNotification: onNotification,
      onTaskEnd: onTaskEnd,
    );
    var current = task;

    Future<AgentTask> save(AgentTask next) => tx.save(next);

    Future<AgentTask> transition(AgentTaskStatus status, String description) =>
        tx.transition(status, description);

    // 方案审批裁决：详见 [PlanApprovalFlow.resolve]；返回 true 表示
    // 已批准并已切回执行模式，调用方回到循环顶部以新模式继续。
    Future<bool> resolvePlanApproval(
      ToolCallEvent event,
      AgentToolCallRequest call,
      String plan,
    ) async {
      final restart = await planApproval.resolve(event, call, plan, cancel);
      current = tx.current;
      return restart;
    }

    // 本轮流式产物的兜底收尾：一般性异常穿透到外层 catch、或上一轮
    // 强停 break 后走到 cancelled 终态时，把半途的思考/正文定格、
    // 流式预建与提前执行的工具事件按中断回填，避免工具行永久停在
    // running。每轮循环重新指向当轮的 writer/binder/eager；各组件
    // 收尾均幂等（超限路径已就地收尾过的，这里重复调用无害）。
    Future<void> Function()? failTurnArtifacts;

    try {
      if (current.status != AgentTaskStatus.running) {
        current = await save(
          current.copyWith(
            status: AgentTaskStatus.running,
            updatedAt: DateTime.now(),
          ),
        );
      }

      // 恢复语义（L7）：上次进程死亡时半途的工具调用（仍 running /
      // waitingApproval）按失败回填，重放时模型可重新发起并重过审批；
      // 例外：Plan 模式下挂起中的方案审批（exit_plan_mode）不回填，
      // 下方直接重建审批挂起，不用模型重发一轮。
      final pendingPlanApproval = await backfillInterruptedToolCalls(
        store,
        current.id,
        keepPendingPlanApproval: current.mode == AgentSessionMode.plan,
      );
      if (pendingPlanApproval != null) {
        final plan = planOfArgs(pendingPlanApproval.argsDetail);
        if (plan.isEmpty) {
          await store.updateToolCall(
            current.id,
            pendingPlanApproval,
            state: AgentToolCallState.failure,
            resultSummary: '进程中断，未执行完成',
          );
        } else {
          // 批准/拒绝都继续进循环：批准后模式已切回执行模式，
          // 下一轮按新模式的工具目录继续跑，无需重启运行。
          await resolvePlanApproval(
            pendingPlanApproval,
            AgentToolCallRequest(
              id: pendingPlanApproval.id,
              name: kToolExitPlanMode,
              argsJson: pendingPlanApproval.argsDetail ?? '{}',
              argSummary: '请求批准方案',
            ),
            plan,
          );
        }
      }

      outer:
      while (true) {
        // ① 安全点：排队消息正式进上下文（L3）。
        await store.consumeQueuedUserMessages(current.id);

        // ② 取消/暂停/预算检查。
        if (cancel.cancelRequested) {
          // 上一轮因强停 break 出工具循环时可能残留未执行的预建事件，
          // 终态前统一按中断回填（幂等），不留永久 running 的工具行。
          await failTurnArtifacts?.call();
          current = await transition(AgentTaskStatus.cancelled, '用户强制终止');
          return;
        }
        final hookStop = hookStopSignal?.call();
        if (hookStop != null) {
          current = await transition(
            AgentTaskStatus.cancelled,
            'hook 终止任务：$hookStop',
          );
          return;
        }
        if (cancel.pauseRequested) {
          current = await transition(AgentTaskStatus.paused, '用户暂停');
          return;
        }
        final over = budget.exceededReason;
        if (over != null) {
          current = await transition(AgentTaskStatus.paused, over);
          return;
        }

        // ③ 组上下文 + ④ LLM 流式调用（文本原位 upsert，L6）。
        budget.recordRound();
        current = await save(
          current.copyWith(
            rounds: current.rounds + 1,
            updatedAt: DateTime.now(),
          ),
        );
        onTurnStart?.call();
        final events = await store.getEvents(current.id);
        final writer = StreamingEventWriter(store, current.id, live: liveText);
        // attempt_completion 的 result 参数边生成边显示（控制工具不走预建事件）。
        final finishStream = FinishResultStreamer(
          store,
          current.id,
          kToolAttemptCompletion,
          live: toolStream,
        );
        controlFlow.completionCardLookup = finishStream.cardFor;
        // 工具调用参数一流完就先落「执行中」事件（不等整轮结束），
        // UI 实时看到块；后续执行循环按 id 复用预建事件。
        const engineTools = {
          kToolUpdatePlan,
          kToolAskUser,
          kToolAttemptCompletion,
          kToolEnterPlanMode,
          kToolExitPlanMode,
        };
        bool internalTool(String name) =>
            engineTools.contains(name) || name == kToolSpawnSubagent;
        final binder = TurnStreamBinder(
          store: store,
          taskId: current.id,
          isInternalTool: internalTool,
          toolStream: toolStream,
        );
        final eager = StreamingToolRunner(
          cancel: cancel,
          maxConcurrent: kMaxConcurrentReadTools,
        );

        // 事件 ID 在审批与执行之间保持一致，即使模型复用 call.id 或参数已脱敏。
        AgentToolCallRequest bindEvent(
          AgentToolCallRequest call,
          ToolCallEvent event,
        ) => call.copyWith(
          invocation: (
            workspaceId: current.workspaceId,
            taskId: current.id,
            eventId: event.id,
          ),
        );

        // 单个工具的执行 + 结果落库（串行 / 只读并发段 / 流内提前执行
        // 共用）：带超时，超时自己发出的中断信号按代号定向回收，
        // 不影响同轮其他工具，也不吞窗口内用户的新打断。
        Future<void> runToolCall(
          AgentToolCallRequest call,
          ToolCallEvent event,
        ) async {
          final gate = beforeMutatingTool;
          if (gate != null) {
            var scope = const ToolCheckpointScope.allRepos();
            try {
              scope = tools.checkpointScope(call);
            } catch (_) {}
            if (scope.kind != ToolCheckpointScopeKind.none) {
              await gate(call, scope);
            }
          }
          final stopwatch = Stopwatch()..start();
          var timeoutInterruptGen = 0;
          // 超时分级：长命令类工具（终端等）由执行器按调用参数放宽兜底，
          // 其余维持预算一刀切值。
          final timeout = tools.timeoutFor(call, budget.toolTimeout);
          final pending = tools.execute(call, cancel);
          final result = await pending.timeout(
            timeout,
            onTimeout: () {
              // 同时中止仍在运行的底层工具，避免模型重发同一命令时
              // 与旧命令并发（双重执行）。
              timeoutInterruptGen = cancel.requestToolInterrupt();
              // 补丁可能正在撤销前面已落盘的文件。恢复未确认时暂停，
              // 防止下一轮基于中间状态继续写入或重复应用。
              if (call.name == 'apply_patch') {
                return pending.timeout(
                  kAgentToolTimeoutGrace,
                  onTimeout: () {
                    cancel.requestPause();
                    return const AgentToolResult(
                      ok: false,
                      summary: '补丁超时，恢复状态待确认',
                      detail: '已请求中断，后端仍未返回。请检查工作区和检查点后再继续。',
                    );
                  },
                );
              }
              // 超时不只回一句「超时 ✗」：附上已流出的部分输出
              // （头尾摘录），模型能看到跑到哪、决定下一步。
              final partial = tools.partialOutput(call);
              final base = '工具执行超过 ${timeout.inSeconds}s 未返回，已请求中断。';
              return AgentToolResult(
                ok: false,
                summary: '超时 ✗',
                detail: partial == null || partial.trim().isEmpty
                    ? base
                    : '$base\n以下是超时前已产生的部分输出（头尾摘录）：\n'
                          '${clipAgentTimeoutPartialOutput(partial)}',
              );
            },
          );
          stopwatch.stop();
          if (timeoutInterruptGen > 0) {
            cancel.consumeToolInterruptOf(timeoutInterruptGen);
          }
          await store.updateToolCall(
            current.id,
            event,
            state: result.ok
                ? AgentToolCallState.success
                : AgentToolCallState.failure,
            resultSummary: result.summary,
            resultDetail: result.detail,
            resultOverflowPath: result.overflowPath,
            imagePath: result.imagePath,
            imageMimeType: result.imageMimeType,
            previewPath: result.previewPath,
            elapsed: stopwatch.elapsed,
          );
          budget.recordToolResult(ok: result.ok);
        }

        // 边流边跑（对标 CC StreamingToolExecutor）：参数一流完，
        // 只读（并发安全）且审批直通（allow）的调用立即开始执行，
        // 不等整轮流完；不满足条件（写类/需审批/控制工具）回退
        // 正常执行循环。evaluate 失败也回退，不中断 LLM 流。
        Future<void> maybeStartEager(AgentToolCallRequest call) async {
          if (!eager.canStart || internalTool(call.name)) return;
          if (cancel.stopRequested || cancel.toolInterruptRequested) return;
          try {
            if (!tools.isConcurrencySafe(call)) return;
            if (await approval.evaluate(call, current) !=
                ApprovalRequirement.allow) {
              return;
            }
          } catch (_) {
            return;
          }
          final event = await binder.claimEvent(call);
          eager.start(
            call.id,
            () => runToolCall(bindEvent(call, event), event),
          );
        }

        // 本轮中止善后：先兄弟中止仍在跑的提前执行调用，再把
        // 尚未执行的预建事件按中断回填。
        Future<void> failPendingToolEvents() async {
          await eager.abortAndDrain();
          await binder.failAllPending();
        }

        failTurnArtifacts = () async {
          await writer.finish('');
          await finishStream.abort();
          await binder.failStreaming();
          await failPendingToolEvents();
        };

        Future<AgentLlmTurn> callTurn() => llm.completeTurn(
          AgentLlmContext(
            task: current,
            events: events,
            microCompactEnabled:
                budget.microCompactEnabled || _overflowDrainAttempted,
            microCompactTriggerChars: _overflowDrainAttempted
                ? min(
                    kOverflowDrainTriggerChars,
                    budget.microCompactTriggerChars,
                  )
                : budget.microCompactTriggerChars,
            contextLimitTokens: budget.contextLimitTokens,
            escalateOutputTokens: _outputTokensEscalated,
          ),
          cancel: cancel,
          onReasoningDelta: writer.onReasoningDelta,
          onTextDelta: writer.onTextDelta,
          // 工具块建事件前先把当前思考/正文段定稿落库（seq 顺序 =
          // 模型输出顺序）；工具之后的文本另起新段，保持交错顺序。
          onToolCallDelta: (streamKey, toolName, argsTextSoFar) async {
            await writer.sealSegments();
            await binder.onToolCallDelta(streamKey, toolName, argsTextSoFar);
            await finishStream.onToolCallDelta(
              streamKey,
              toolName,
              argsTextSoFar,
            );
          },
          onToolCall: (call, streamKey) async {
            await writer.sealSegments();
            await binder.onToolCall(call, streamKey);
            await finishStream.onToolCall(call, streamKey);
            await maybeStartEager(call);
          },
        );
        final AgentLlmTurn turn;
        try {
          turn = await callTurn();
        } catch (e) {
          // 上下文超限恢复梯队（对标 CC prompt-too-long 分级恢复）：
          // 第一级 drain 折叠（不调 LLM、零成本），仍超限才走第二级
          // 反应式 LLM 压缩；两级各只尝试一次，再超限报错（防死循环）。
          if (!isContextOverflowError(e)) rethrow;
          // 半途流出的思考/正文定格落库，避免流式事件永久 streaming；
          // 本轮已流式预建/已提前执行的工具按中断回填收敛，
          // 避免永久 running。
          await writer.finish('');
          await finishStream.abort();
          await binder.failStreaming();
          await failPendingToolEvents();
          if (!_overflowDrainAttempted) {
            _overflowDrainAttempted = true;
            await store.appendStatusChange(
              current.id,
              '上下文超限（供应商拒绝），折叠旧工具输出后重试本轮',
            );
            continue;
          }
          if (_reactiveCompactAttempted) rethrow;
          _reactiveCompactAttempted = true;
          await store.appendStatusChange(current.id, '上下文超限（供应商拒绝），兜底压缩后重试本轮');
          // 强制压缩（失败向上抛 → 任务 failed，因为不压缩重试也必然超限）；
          // 压缩后回到循环顶部重试本轮（重读事件，折叠视图已缩小）。
          await _compaction.maybeCompact(current, events, force: true);
          continue;
        }
        await writer.finish(turn.text);
        await finishStream.finish();
        // 完成卡片流了但调用没随 turn 返回（中断/被停）：按中断回填。
        if (!turn.toolCalls.any((c) => c.name == kToolAttemptCompletion)) {
          await finishStream.abort();
        }
        // 流中断时未闭合/未回到 turn 的预建事件按失败回填；已提前
        // 执行但未回到 turn 的调用按兄弟中止收敛，避免永久 running。
        final returnedIds = {for (final c in turn.toolCalls) c.id};
        final interruptedToolAttempts =
            await binder.failStreaming() +
            await binder.failUnreturned(returnedIds) +
            await eager.drainUnreturned(returnedIds);

        if (turn.toolCalls.isNotEmpty) _noToolMistakes = 0;

        budget.recordTurnUsage(
          totalTokens: turn.tokensUsed,
          contextTokens: turn.contextTokens,
        );
        current = await save(
          current.copyWith(
            tokenCount: current.tokenCount + turn.tokensUsed,
            contextTokens: turn.contextTokens > 0
                ? turn.contextTokens
                : current.contextTokens,
            // 记住实测轮次：供应商不回 usage 时沿用旧值，UI 据此提示滞后。
            contextTokensRound: turn.contextTokens > 0
                ? current.rounds
                : current.contextTokensRound,
            contextHistory: appendContextSample(
              current.contextHistory,
              current.rounds,
              turn.contextTokens,
            ),
            updatedAt: DateTime.now(),
            lastEventSummary: turn.text.isNotEmpty
                ? turn.text
                : current.lastEventSummary,
          ),
        );

        // 暂停/强停会中断 LLM 流并返回无工具调用的 turn，不能据此判
        // 收尾；回到循环顶部走 paused/cancelled 分支。
        if (cancel.stopRequested) {
          await failPendingToolEvents();
          continue;
        }

        // 「立即打断并发送」在 LLM 流阶段命中：turn 已被截断，
        // 消费打断标记回到循环顶部先注入排队消息，不按
        // 「无工具调用」判收尾。
        if (cancel.consumeToolInterrupt()) {
          await failPendingToolEvents();
          continue;
        }

        // ⑤ 无工具调用（对标 Roo Code / Cline）：任务只能经 attempt_completion
        // 结束、经 ask_user 等待用户；没调工具的回复一律不结束任务。
        if (turn.toolCalls.isEmpty) {
          // 模型发过工具调用但没流完（截断/网关丢块）：失败回填已让
          // 模型下轮看到「已中断 ✗」重发；计入连续失败熔断。
          if (interruptedToolAttempts > 0) {
            budget.recordToolResult(ok: false);
            continue;
          }
          // 输出因 token 上限被截断：注入续跑指令（有界）。
          if (turn.truncated && _lengthContinues < _kMaxLengthContinues) {
            _lengthContinues++;
            _outputTokensEscalated = true;
            await store.appendUserMessage(
              current.id,
              '[系统] 输出被截断，自动续跑（$_lengthContinues/$_kMaxLengthContinues）。'
              '上一条回复因达到输出 token 上限被截断，任务尚未结束。'
              '请从截断处继续完成剩余工作。',
            );
            continue;
          }
          // 未按协议结束（对标 Cline noToolsUsed + consecutiveMistakeLimit）：
          // 回灌错误要求使用工具；连续达到上限后暂停交给用户。
          _noToolMistakes++;
          if (_noToolMistakes <= _kMaxNoToolMistakes) {
            await store.appendUserMessage(
              current.id,
              '[系统] 回复未调用工具（$_noToolMistakes/$_kMaxNoToolMistakes）。'
              '[ERROR] 你上一条回复没有调用任何工具，任务不会因此结束。'
              '每条回复都必须调用工具：\n'
              '- 还有工作要做：直接调用相应工具继续执行；\n'
              '- 需要用户回答或做决定：调用 ask_user；\n'
              '- 任务已全部完成：调用 attempt_completion，把最终答复写进 result。',
            );
            continue;
          }
          // 续跑额度用完后仍在截断：根因是输出 token 上限不够，不是模型
          // 不肯调工具。照实说，否则用户只会看到「未调用工具」而不知道
          // 该去调大输出上限。
          final truncatedOut =
              turn.truncated && _lengthContinues >= _kMaxLengthContinues;
          final reason = truncatedOut
              ? '输出因 token 上限被截断，自动续跑额度已用尽'
                    '（$_kMaxLengthContinues/$_kMaxLengthContinues），'
                    '以上内容可能不完整，已暂停。可调大输出 token 上限或补充指示后继续'
              : '模型连续 $_kMaxNoToolMistakes 次回复未调用工具，已暂停。'
                    '可补充指示后继续';
          current = await transition(AgentTaskStatus.paused, reason);
          onNotification?.call(reason, 'paused');
          return;
        }

        // ⑥ 逐个执行工具调用；同一轮连续的 spawn_subagent 成批并行，
        // 连续的只读（并发安全）调用成批并发（对标 CC
        // runToolsConcurrently），写/执行类保持串行。
        for (var i = 0; i < turn.toolCalls.length; i++) {
          final call = turn.toolCalls[i];
          if (call.name == kToolSpawnSubagent) {
            final batch = <AgentToolCallRequest>[call];
            while (i + 1 < turn.toolCalls.length &&
                turn.toolCalls[i + 1].name == kToolSpawnSubagent) {
              batch.add(turn.toolCalls[++i]);
            }
            await runSubagentBatch(
              store: store,
              budget: budget,
              launcher: subagents,
              current: current,
              batch: batch,
              cancel: cancel,
              beforeMutatingTool: beforeMutatingTool,
            );
            if (cancel.stopRequested) break;
            continue;
          }
          // 控制工具在引擎内处理（详见 [ControlToolFlow]）。
          final controlOutcome = await controlFlow.handle(
            call,
            failPendingToolEvents: failPendingToolEvents,
            resolvePlanApproval: resolvePlanApproval,
          );
          if (controlOutcome != null) {
            current = tx.current;
            switch (controlOutcome) {
              case ControlToolOutcome.nextCall:
                continue;
              case ControlToolOutcome.nextTurn:
                continue outer;
              case ControlToolOutcome.stopRun:
                return;
            }
          }

          // 流内已提前执行：等它跑完即可，不重复执行；后置的
          // 停止/hook/打断检查与串行路径同款。
          final eagerRun = eager.take(call.id);
          if (eagerRun != null) {
            await eagerRun;
            if (cancel.stopRequested) break;
            final eagerHookStop = hookStopSignal?.call();
            if (eagerHookStop != null) {
              await failPendingToolEvents();
              current = await transition(
                AgentTaskStatus.cancelled,
                'hook 终止任务：$eagerHookStop',
              );
              return;
            }
            if (cancel.consumeToolInterrupt()) {
              await failPendingToolEvents();
              break;
            }
            continue;
          }

          // 只读并发段：连续≥ 2 个并发安全且审批直通（allow）的调用
          // 成批 Future.wait 并行；遇到需要审批/禁止/不安全的调用在
          // 其前截断，剩余的回到串行路径逐个处理（evaluate 有缓存，
          // 重评不重跑 hooks）。
          if (tools.isConcurrencySafe(call)) {
            final batch = <AgentToolCallRequest>[];
            var j = i;
            while (j < turn.toolCalls.length &&
                batch.length < kMaxConcurrentReadTools &&
                !internalTool(turn.toolCalls[j].name) &&
                tools.isConcurrencySafe(turn.toolCalls[j]) &&
                await approval.evaluate(turn.toolCalls[j], current) ==
                    ApprovalRequirement.allow) {
              batch.add(turn.toolCalls[j]);
              j++;
            }
            if (batch.length >= 2) {
              i = j - 1;
              // 批内已提前执行的直接接管在跑的 future，不重复执行。
              final futures = <Future<void>>[];
              for (final c in batch) {
                final running = eager.take(c.id);
                if (running != null) {
                  futures.add(running);
                  continue;
                }
                final event = await binder.claimEvent(c);
                futures.add(runToolCall(bindEvent(c, event), event));
              }
              await Future.wait(futures);
              if (cancel.stopRequested) break;
              final batchHookStop = hookStopSignal?.call();
              if (batchHookStop != null) {
                await failPendingToolEvents();
                current = await transition(
                  AgentTaskStatus.cancelled,
                  'hook 终止任务：$batchHookStop',
                );
                return;
              }
              if (cancel.consumeToolInterrupt()) {
                await failPendingToolEvents();
                break;
              }
              continue;
            }
            // 不足两个可并发的调用：走下方串行路径。
          }

          var event = await binder.claimEvent(call);
          final boundCall = bindEvent(call, event);

          // 审批（L2）：拒绝回填继续跑；挂起无超时。
          final requirement = await approval.evaluate(boundCall, current);
          if (requirement is ApprovalFailure) {
            await store.updateToolCall(
              current.id,
              event,
              state: AgentToolCallState.failure,
              resultSummary: requirement.summary,
              resultDetail: requirement.detail,
            );
            budget.recordToolResult(ok: false);
            continue;
          }
          if (requirement == ApprovalRequirement.forbid) {
            event = await store.updateToolCall(
              current.id,
              event,
              state: AgentToolCallState.denied,
              resultSummary: '策略禁止',
            );
            budget.recordToolResult(ok: false);
            continue;
          }
          if (requirement == ApprovalRequirement.needsUser) {
            event = await store.updateToolCall(
              current.id,
              event,
              state: AgentToolCallState.waitingApproval,
            );
            current = await transition(
              AgentTaskStatus.waitingApproval,
              '等待审批：${call.name}',
            );
            onNotification?.call('等待审批：${call.name}', 'approval');
            final verdict = await approval.waitForVerdict(
              boundCall,
              current,
              cancel,
            );
            if (!verdict.approved) {
              event = await store.updateToolCall(
                current.id,
                event,
                state: AgentToolCallState.denied,
                resultSummary: '用户拒绝：${verdict.reason}',
              );
              current = await transition(AgentTaskStatus.running, '继续执行');
              budget.recordToolResult(ok: false);
              continue;
            }
            event = await store.updateToolCall(
              current.id,
              event,
              state: AgentToolCallState.running,
            );
            current = await transition(AgentTaskStatus.running, '审批通过，继续执行');
            // 审批等待期间遗留的打断标记是针对「挂起中的审批」的（打断
            // 发送会同步把挂起审批按拒绝回填）；能走到这里说明用户最终
            // 选择了批准，先消费掉陈旧标记，避免刚批准的工具被瞬间打断
            // 而没有真正执行。排队消息仍会在下一轮循环顶部正常注入。
            cancel.consumeToolInterrupt();
          }

          await runToolCall(boundCall, event);

          if (cancel.stopRequested) break;
          // hook 输出 continue:false：中止本轮剩余工具并终止整个任务，
          // stopReason 展示给用户。
          final toolHookStop = hookStopSignal?.call();
          if (toolHookStop != null) {
            await failPendingToolEvents();
            current = await transition(
              AgentTaskStatus.cancelled,
              'hook 终止任务：$toolHookStop',
            );
            return;
          }
          // 「立即打断并发送」在工具阶段命中：中止本轮剩余工具，
          // 剩余预建事件按中断回填，回到循环顶部先注入排队消息。
          if (cancel.consumeToolInterrupt()) {
            await failPendingToolEvents();
            break;
          }
        }

        // 兄弟中止：本轮中途退出（暂停/打断/break）时，仍在跑的
        // 提前执行调用定向中断并等待收敛，不把 future 泄出本轮。
        await eager.abortAndDrain();

        onTurnEnd?.call();

        // ⑦ 自动 compaction（设计初稿 §5.3）：重放视图超阈值时把最早
        // 一段摘要成 CompactionEvent；失败不阻断任务（下轮再试）。
        // 复用本轮开头读的事件列表（事件只在尾部追加，前缀选择
        // 不受影响），避免每轮额外一次全表读取+解码。
        try {
          await _compaction.maybeCompact(current, events);
        } catch (e) {
          await _compaction.handleFailure(current, e);
        }
      }
    } catch (e) {
      // 非超限的一般性异常（网络断/供应商 5xx 等）也要收尾本轮流式
      // 产物，否则半途的流式工具事件永久停在 running（UI 永远转圈）。
      // 超限路径已就地收尾过，这里重复调用是幂等 no-op；收尾自身
      // 失败不掩盖原始错误。
      try {
        await failTurnArtifacts?.call();
      } catch (_) {}
      await store.appendStatusChange(current.id, '执行出错：$e');
      await gateway.save(
        current.copyWith(
          status: AgentTaskStatus.failed,
          updatedAt: DateTime.now(),
          lastEventSummary: '执行出错：$e',
        ),
      );
      onTaskFailed?.call('$e');
    }
  }
}
