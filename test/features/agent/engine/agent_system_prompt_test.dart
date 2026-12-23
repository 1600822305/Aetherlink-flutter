import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/agent/application/engine/agent_engine.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/agent_system_prompt.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_event.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_profile.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_task.dart';

void main() {
  final now = DateTime(2026, 1, 1);

  AgentTask task(AgentSessionMode mode) => AgentTask(
    id: 't1',
    profileId: 'p1',
    title: '测试',
    workspaceId: 'w1',
    workspaceName: '工作区',
    status: AgentTaskStatus.running,
    mode: mode,
    createdAt: now,
    updatedAt: now,
  );

  const profile = AgentProfile(
    id: 'p1',
    name: '通用',
    emoji: '🤖',
    systemPrompt: '',
    tools: {},
  );

  ToolCallEvent exitPlanEvent(AgentToolCallState state, {String? plan}) =>
      ToolCallEvent(
        id: 'e1',
        seq: 1,
        at: now,
        toolName: kToolExitPlanMode,
        argSummary: '请求批准方案',
        state: state,
        argsDetail: plan == null ? null : jsonEncode({'plan': plan}),
      );

  String filePrompt(AgentSessionMode mode, {String workspaceId = 'w1'}) =>
      buildAgentSystemPrompt(
        task: task(mode).copyWith(workspaceId: workspaceId),
        profile: profile.copyWith(tools: {AgentToolGroup.fileEditor}),
        events: const [],
      );

  test('文件组关闭时不提示文件工具', () {
    final prompt = buildAgentSystemPrompt(
      task: task(AgentSessionMode.code),
      profile: profile,
      events: const [],
    );
    for (final name in [
      'list_files',
      'search_files',
      'read_file',
      'apply_patch',
    ]) {
      expect(prompt, isNot(contains(name)));
    }
  });

  test('只读模式仅提示定位和读取，计划模式保留提交审批指引', () {
    for (final mode in [AgentSessionMode.ask, AgentSessionMode.plan]) {
      final prompt = filePrompt(mode);
      expect(prompt, contains('read_file_outline'));
      expect(prompt, contains('read_file '));
      for (final name in ['edit', 'write', 'apply_patch']) {
        expect(prompt, isNot(contains(name)));
      }
      expect(prompt.contains(kToolExitPlanMode), mode == AgentSessionMode.plan);
    }
  });

  test('写模式区分单文件与跨文件，未绑定时不推荐补丁', () {
    for (final mode in [AgentSessionMode.code, AgentSessionMode.auto]) {
      final prompt = filePrompt(mode);
      expect(prompt, contains('edit'));
      expect(prompt, contains('write'));
      expect(prompt, contains('apply_patch'));
      expect(prompt, contains('dry_run'));
      expect(filePrompt(mode, workspaceId: ''), isNot(contains('apply_patch')));
    }
  });

  test('同时开放文件和终端时明确文件操作边界，区分 edit 的批量参数', () {
    String prompt(AgentSessionMode mode) => buildAgentSystemPrompt(
      task: task(mode),
      profile: profile.copyWith(
        tools: {AgentToolGroup.fileEditor, AgentToolGroup.terminal},
      ),
      events: const [],
    );
    for (final mode in [AgentSessionMode.code, AgentSessionMode.auto]) {
      expect(prompt(mode), contains('edit 的 edits 数组'));
      expect(prompt(mode), contains('禁止用重定向'));
      expect(prompt(mode), contains('preview_html'));
    }
    expect(prompt(AgentSessionMode.plan), isNot(contains('终端用于')));
    expect(filePrompt(AgentSessionMode.code), isNot(contains('终端用于')));
  });

  test('已批准方案置尾注入系统提示（非 Plan 模式）', () {
    final prompt = buildAgentSystemPrompt(
      task: task(AgentSessionMode.code),
      profile: profile,
      events: [exitPlanEvent(AgentToolCallState.success, plan: '## 最终方案')],
    );
    expect(prompt, contains('[已批准的实施方案]'));
    expect(prompt, contains('## 最终方案'));
  });

  test('Plan 模式不注入已批准方案（方案尚在修订中）', () {
    final prompt = buildAgentSystemPrompt(
      task: task(AgentSessionMode.plan),
      profile: profile,
      events: [exitPlanEvent(AgentToolCallState.success, plan: '## 最终方案')],
    );
    expect(prompt, isNot(contains('[已批准的实施方案]')));
  });

  test('未批准（denied/waiting）方案不注入', () {
    final prompt = buildAgentSystemPrompt(
      task: task(AgentSessionMode.code),
      profile: profile,
      events: [exitPlanEvent(AgentToolCallState.denied, plan: '## 被拒方案')],
    );
    expect(prompt, isNot(contains('## 被拒方案')));
  });

  test('多次批准取最近一次的方案', () {
    final prompt = buildAgentSystemPrompt(
      task: task(AgentSessionMode.code),
      profile: profile,
      events: [
        exitPlanEvent(AgentToolCallState.success, plan: '## 方案 v1'),
        ToolCallEvent(
          id: 'e2',
          seq: 2,
          at: now,
          toolName: kToolExitPlanMode,
          argSummary: '请求批准方案',
          state: AgentToolCallState.success,
          argsDetail: jsonEncode({'plan': '## 方案 v2'}),
        ),
      ],
    );
    expect(prompt, contains('## 方案 v2'));
    expect(prompt, isNot(contains('## 方案 v1')));
  });

  test('参数缺失或非法 JSON 时安全跳过', () {
    final prompt = buildAgentSystemPrompt(
      task: task(AgentSessionMode.code),
      profile: profile,
      events: [
        ToolCallEvent(
          id: 'e1',
          seq: 1,
          at: now,
          toolName: kToolExitPlanMode,
          argSummary: '请求批准方案',
          state: AgentToolCallState.success,
          argsDetail: '不是 JSON',
        ),
      ],
    );
    expect(prompt, isNot(contains('[已批准的实施方案]')));
  });
}
