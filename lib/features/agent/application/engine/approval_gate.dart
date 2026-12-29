import 'package:aetherlink_flutter/features/agent/application/engine/agent_cancellation.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/agent_llm_client.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_task.dart';

sealed class ApprovalEvaluation {}

enum ApprovalRequirement implements ApprovalEvaluation {
  allow,
  needsUser,
  forbid,
}

/// 准备审批所需的数据不可用，工具失败并回填原因，不发起用户审批。
final class ApprovalFailure implements ApprovalEvaluation {
  const ApprovalFailure(this.summary, this.detail);

  final String summary;
  final String detail;
}

/// 用户裁决（挂起无超时——初稿 §4.2：超时挂起而非拒绝）。
/// [editedPlan] / [autoAccept] 仅方案审批（exit_plan_mode）使用：
/// 用户编辑后批准的方案全文 / 批准并切 Auto 模式免审执行。
class ApprovalVerdict {
  const ApprovalVerdict.approved({this.editedPlan, this.autoAccept = false})
    : approved = true,
      reason = '';

  const ApprovalVerdict.denied(this.reason)
    : approved = false,
      editedPlan = null,
      autoAccept = false;

  final bool approved;
  final String reason;
  final String? editedPlan;
  final bool autoAccept;
}

/// 审批抽象（三层策略：工具风险分级 → 运行级策略 → 白名单，初稿 §七）。
/// 骨架期用 [AutoApprovalGate]；接真实现时复用 tool_confirmation_service
/// + 工具授权白名单。
abstract class ApprovalGate {
  Future<ApprovalEvaluation> evaluate(
    AgentToolCallRequest call,
    AgentTask task,
  );

  /// [evaluate] 返回 needsUser 后挂起等用户裁决。
  Future<ApprovalVerdict> waitForVerdict(
    AgentToolCallRequest call,
    AgentTask task,
    AgentCancellationToken cancel,
  );
}

/// 全部直通（骨架期演示用）。
class AutoApprovalGate implements ApprovalGate {
  const AutoApprovalGate();

  @override
  Future<ApprovalRequirement> evaluate(
    AgentToolCallRequest call,
    AgentTask task,
  ) async => ApprovalRequirement.allow;

  @override
  Future<ApprovalVerdict> waitForVerdict(
    AgentToolCallRequest call,
    AgentTask task,
    AgentCancellationToken cancel,
  ) async => const ApprovalVerdict.approved();
}
