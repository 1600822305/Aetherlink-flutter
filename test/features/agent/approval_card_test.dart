import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/agent/application/agent_providers.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/agent_approval_registry.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/agent_llm_client.dart';
import 'package:aetherlink_flutter/features/agent/data/datasources/local/agent_converters.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_event.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_task.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/event_stream/tiles/approval_card.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/widgets/patch_preview_button.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_redaction.dart';

class _Tasks extends AgentTasks {
  @override
  List<AgentTask> build() => const [];
}

const _raw =
    r'{"patch": "*** Begin Patch\n*** Add File: a.txt\n+token=test-value\n*** End Patch"}';

AgentToolCallRequest _call(String eventId) => AgentToolCallRequest(
  id: 'reused',
  name: 'apply_patch',
  argsJson: _raw,
  argSummary: 'a.txt',
  invocation: (workspaceId: 'w', taskId: 'task', eventId: eventId),
);

void main() {
  test('历史 MCP 事件从数据库读取时提供脱敏视图', () {
    final event =
        decodeAgentEvent(
              id: 'history',
              seq: 1,
              at: DateTime(2026),
              kind: 'tool_call',
              payloadJson: jsonEncode({
                'toolName': 'manage_mcp',
                'state': 'success',
                'argsDetail': '{"config":{"env":{"CUSTOM":"old-value"}}}',
              }),
            )
            as ToolCallEvent;
    expect(event.argsDetail, isNot(contains('old-value')));
    expect(event.argsDetail, contains('CUSTOM'));
  });

  testWidgets('只允许当前事件审批，参数脱敏和 JSON 空白不影响原始补丁预览', (tester) async {
    final container = ProviderContainer(
      overrides: [agentTasksProvider.overrideWith(_Tasks.new)],
    );
    addTearDown(container.dispose);
    final registry = container.read(agentApprovalRegistryProvider.notifier);
    final verdict = registry.request('task', _call('current'));
    final safe = safeToolArgsText(_raw, toolName: 'apply_patch');
    expect(safe, isNot(contains('test-value')));

    ApprovalCard card(String id) => ApprovalCard(
      taskId: 'task',
      event: ToolCallEvent(
        id: id,
        seq: id == 'current' ? 2 : 1,
        at: DateTime(2026),
        toolName: 'apply_patch',
        state: AgentToolCallState.waitingApproval,
        argSummary: 'a.txt',
        argsDetail: safe,
      ),
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: Column(children: [card('old'), card('current')]),
          ),
        ),
      ),
    );
    final approve = find.widgetWithText(FilledButton, '批准');
    final reject = find.widgetWithText(OutlinedButton, '拒绝');
    expect(tester.widget<FilledButton>(approve.first).onPressed, isNull);
    expect(tester.widget<OutlinedButton>(reject.first).onPressed, isNull);
    expect(tester.widget<FilledButton>(approve.last).onPressed, isNotNull);
    expect(tester.widget<OutlinedButton>(reject.last).onPressed, isNotNull);
    final previews = find.byType(PatchPreviewButton);
    expect(tester.widget<PatchPreviewButton>(previews.first).args, safe);
    expect(tester.widget<PatchPreviewButton>(previews.last).args, _raw);
    final oldCallback = tester.widget<FilledButton>(approve.last).onPressed!;
    await tester.tap(approve.last);
    expect((await verdict).approved, isTrue);

    final next = registry.request('task', _call('new'));
    oldCallback();
    expect(container.read(agentApprovalRegistryProvider)['task'], isNotNull);
    registry.respond('task', const AgentApprovalDecision(approved: false));
    expect((await next).approved, isFalse);
    await tester.pump();
  });
}
