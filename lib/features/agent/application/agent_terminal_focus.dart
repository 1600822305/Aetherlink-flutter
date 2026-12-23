import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/app/di/agent_terminal_access.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_task_selectors.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_task_providers.dart';
import 'package:aetherlink_flutter/features/agent/application/checkpoint_stats_provider.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/agent_tool_stream.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_event.dart';

/// 仅监听会话集合与执行状态，命令输出由视图单独订阅。
final agentTerminalSessionsProvider = Provider.autoDispose
    .family<List<PooledWorkspaceSession>, String>((ref, taskId) {
      final workspaceId = ref.watch(
        agentTaskProvider(taskId).select((t) => t?.workspaceId),
      );
      if (workspaceId == null || workspaceId.isEmpty) return const [];
      final manager = ref.watch(agentSessionPoolManagerProvider);
      void changed() => ref.invalidateSelf();
      manager.addListener(changed);
      manager.executionChanges.addListener(changed);
      ref.onDispose(() {
        manager.removeListener(changed);
        manager.executionChanges.removeListener(changed);
      });
      return agentAliveSessions(manager, workspaceId, taskId);
    });

/// 点击时冻结会话与执行身份。用户在列表中主动选中的会话也要防止跳转途中换代。
class AgentTerminalTarget {
  AgentTerminalTarget(this.taskId, this.session, {this.eventId})
    : executionId = session.executionId,
      generation = session.executionGeneration;

  final String taskId;
  final PooledWorkspaceSession session;
  final String? eventId;
  final String? executionId;
  final int generation;

  bool get isCurrent =>
      session.alive &&
      session.executionGeneration == generation &&
      session.executionId == executionId;

  bool matchesIn(
    WorkspaceSessionPoolManager manager,
    String? currentWorkspaceId,
  ) =>
      isCurrent &&
      session.taskId == taskId &&
      currentWorkspaceId == session.workspaceId &&
      identical(manager.find(session.id), session);

  bool matches(WidgetRef ref) => matchesIn(
    ref.read(agentSessionPoolManagerProvider),
    ref.read(agentTaskProvider(taskId))?.workspaceId,
  );

  bool get canControl =>
      isCurrent &&
      executionId != null &&
      eventId != null &&
      session.invocation ==
          (
            taskId: taskId,
            workspaceId: session.workspaceId,
            eventId: eventId,
          ) &&
      session.recovery.value == SessionRecovery.none;

  bool markWaiting() => canControl && session.markWaitingInput();

  bool interrupt() {
    if (!canControl) return false;
    session.interrupt();
    return true;
  }
}

final agentTerminalTargetProvider = Provider.autoDispose
    .family<AgentTerminalTarget?, ({String taskId, ToolCallEvent event})>((
      ref,
      key,
    ) {
      final sessions = ref.watch(agentTerminalSessionsProvider(key.taskId));
      if (sessions.isEmpty) return null;
      final workspaceId = ref.watch(
        agentTaskProvider(key.taskId).select((t) => t?.workspaceId),
      );
      if (workspaceId == null) return null;
      return resolveTerminalTarget(
        ref.watch(agentSessionPoolManagerProvider),
        workspaceId: workspaceId,
        taskId: key.taskId,
        event: key.event,
      );
    });

/// 工具事件会在首个参数片段到达时创建，此时命令可能尚未交给 PTY。
final agentTerminalStageProvider = Provider.autoDispose
    .family<String, ({String taskId, ToolCallEvent event})>((ref, key) {
      final submitted = ref.watch(
        agentTerminalTargetProvider(key).select(
          (target) =>
              target?.eventId == key.event.id && target?.executionId != null,
        ),
      );
      if (submitted) return '运行中';
      final receiving = ref.watch(
        agentToolStreamProvider.select(
          (calls) => calls.containsKey(key.event.id),
        ),
      );
      if (receiving) return '接收命令中';
      final snapshots = ref.watch(agentSnapshottingCheckpointsProvider);
      if (snapshots.isNotEmpty) {
        final events = ref.watch(agentTaskEventsProvider(key.taskId)).value;
        if (events != null && events.any((e) => snapshots.contains(e.id))) {
          return '正在保存写前快照';
        }
      }
      return '等待终端执行';
    });

AgentTerminalTarget? resolveTerminalTarget(
  WorkspaceSessionPoolManager manager, {
  required String workspaceId,
  required String taskId,
  required ToolCallEvent event,
}) {
  if (workspaceId.isEmpty || taskId.isEmpty || event.id.isEmpty) return null;
  if (event.toolName == 'terminal_execute') {
    final session = manager.executionFor((
      workspaceId: workspaceId,
      taskId: taskId,
      eventId: event.id,
    ));
    if (session != null) {
      return AgentTerminalTarget(taskId, session, eventId: event.id);
    }
  }
  // 旧卡片只能跳到空闲会话，不能借历史 ID 进入另一条正在运行的命令。
  final id = terminalToolSessionId(event);
  if (id == null) return null;
  final session = manager.find(id);
  if (session == null ||
      !session.belongsTo(taskId, workspaceId) ||
      session.busy) {
    return null;
  }
  return AgentTerminalTarget(taskId, session);
}

Map<String, dynamic>? _object(String? text) {
  if (text == null || text.isEmpty) return null;
  try {
    final value = jsonDecode(text);
    return value is Map<String, dynamic> ? value : null;
  } on FormatException {
    return null;
  }
}

bool isTerminalSessionList(ToolCallEvent event) =>
    event.toolName == 'terminal_session' &&
    _object(event.argsDetail)?['action'] == 'list';

Set<String> terminalListIds(ToolCallEvent event) {
  if (!isTerminalSessionList(event) ||
      event.state != AgentToolCallState.success) {
    return {};
  }
  final result = _object(event.resultDetail);
  final data = result?['data'];
  if (result?['success'] != true || data is! Map) return {};
  final entries = data['sessions'];
  if (entries is! List) return {};
  return {
    for (final entry in entries)
      if (entry is Map && entry['sessionId'] is String)
        entry['sessionId'] as String,
  };
}

/// 只接受成功结果的单一会话 ID。截断结果、参数中的名称和输出正文均不参与匹配。
String? terminalToolSessionId(ToolCallEvent event) {
  if (event.state != AgentToolCallState.success) return null;
  if (event.toolName == 'terminal_session') {
    final action = _object(event.argsDetail)?['action'];
    if (!const {'output', 'write', 'interrupt'}.contains(action)) return null;
  } else if (event.toolName != 'terminal_execute') {
    return null;
  }
  final result = _object(event.resultDetail);
  final data = result?['data'];
  if (result?['success'] != true ||
      data is! Map ||
      data.containsKey('sessions')) {
    return null;
  }
  final id = data['sessionId'];
  return id is String && id.isNotEmpty ? id : null;
}

class AgentTerminalFocusRequest {
  AgentTerminalFocusRequest(this.target);

  final AgentTerminalTarget target;
  String get taskId => target.taskId;
  final DateTime _at = DateTime.now();

  bool get fresh => DateTime.now().difference(_at) < const Duration(seconds: 5);
}

final agentTerminalFocusProvider =
    NotifierProvider.autoDispose<
      AgentTerminalFocusNotifier,
      AgentTerminalFocusRequest?
    >(AgentTerminalFocusNotifier.new);

class AgentTerminalFocusNotifier extends Notifier<AgentTerminalFocusRequest?> {
  @override
  AgentTerminalFocusRequest? build() => null;

  void request(AgentTerminalTarget target) {
    if (target.isCurrent) state = AgentTerminalFocusRequest(target);
  }

  void consume(AgentTerminalFocusRequest request) {
    if (identical(state, request)) state = null;
  }
}
