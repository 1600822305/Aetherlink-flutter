import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/app/di/agent_terminal_access.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_task_selectors.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_terminal_focus.dart';

/// 工作台终端 tab 的状态快照：管理选中会话、跟随目标、操作可用性与只读历史回看。
class WorkbenchTerminalState {
  const WorkbenchTerminalState({
    required this.taskId,
    required this.workspaceId,
    required this.sessions,
    required this.canExec,
    this.unavailableReason,
    this.selectedSessionId,
    this.followTarget,
    this.closedSession,
    this.isFollowStale = false,
    this.isCreating = false,
  });

  final String taskId;
  final String workspaceId;
  final List<PooledWorkspaceSession> sessions;
  final bool canExec;
  final String? unavailableReason;
  final String? selectedSessionId;
  final AgentTerminalTarget? followTarget;
  final PooledWorkspaceSession? closedSession;
  final bool isFollowStale;
  final bool isCreating;

  PooledWorkspaceSession? get activeSession {
    if (isFollowStale || selectedSessionId == null) return null;
    return sessions.where((s) => s.id == selectedSessionId).firstOrNull;
  }

  bool get isViewingClosedHistory =>
      activeSession == null &&
      !isFollowStale &&
      closedSession != null &&
      !closedSession!.alive;

  PooledWorkspaceSession? get displayedSession =>
      activeSession ?? (isViewingClosedHistory ? closedSession : null);

  bool get needsReselect =>
      sessions.isNotEmpty && activeSession == null && !isViewingClosedHistory;

  bool get canCreateSession => canExec && !isCreating;

  bool get isEmpty => sessions.isEmpty && !isViewingClosedHistory;
}

final workbenchTerminalControllerProvider = NotifierProvider.autoDispose
    .family<WorkbenchTerminalController, WorkbenchTerminalState, String>(
      WorkbenchTerminalController.new,
    );

class WorkbenchTerminalController extends Notifier<WorkbenchTerminalState> {
  WorkbenchTerminalController(this.taskId);

  final String taskId;

  String? _lastWorkspaceId;
  String? _selectedId;
  AgentTerminalTarget? _follow;
  PooledWorkspaceSession? _closedSession;
  PooledWorkspaceSession? _previousActive;
  final Set<String> _explicitlyClosedIds = {};
  bool _creating = false;

  @override
  WorkbenchTerminalState build() {
    final workspaceId =
        ref.watch(agentTaskProvider(taskId).select((t) => t?.workspaceId)) ??
        '';
    if (_lastWorkspaceId != workspaceId) {
      _resetForWorkspace(workspaceId);
    }

    ref.listen(agentTerminalFocusProvider, (_, next) {
      if (next != null && next.taskId == taskId && next.fresh) {
        applyFocus(next);
      }
    });

    final pending = ref.read(agentTerminalFocusProvider);
    if (pending != null && pending.taskId == taskId && pending.fresh) {
      _follow = pending.target;
      _selectedId = pending.target.session.id;
      _closedSession = null;
      _scheduleConsume(pending);
    }

    final sessions = ref.watch(agentTerminalSessionsProvider(taskId));
    final manager = ref.watch(agentSessionPoolManagerProvider);
    final capability = sessions.isEmpty
        ? ref.watch(agentTerminalCapabilityProvider(workspaceId))
        : (canExec: true, unavailableReason: null);

    return _resolve(
      workspaceId: workspaceId,
      sessions: sessions,
      manager: manager,
      capability: capability,
    );
  }

  void _resetForWorkspace(String workspaceId) {
    _lastWorkspaceId = workspaceId;
    _selectedId = null;
    _follow = null;
    _closedSession = null;
    _previousActive = null;
    _explicitlyClosedIds.clear();
    _creating = false;
  }

  void _scheduleConsume(AgentTerminalFocusRequest request) {
    unawaited(
      Future<void>.microtask(() {
        if (!ref.mounted) return;
        ref.read(agentTerminalFocusProvider.notifier).consume(request);
      }),
    );
  }

  WorkbenchTerminalState _resolve({
    required String workspaceId,
    required List<PooledWorkspaceSession> sessions,
    required WorkspaceSessionPoolManager manager,
    required AgentTerminalCapability capability,
  }) {
    final selected = _selectedId == null
        ? null
        : sessions.where((s) => s.id == _selectedId).firstOrNull;

    if (selected != null) {
      _closedSession = null;
    } else if (_selectedId != null &&
        _previousActive != null &&
        _previousActive!.id == _selectedId &&
        !_previousActive!.alive &&
        !_explicitlyClosedIds.contains(_selectedId)) {
      _closedSession = _previousActive;
      _selectedId = null;
      _follow = null;
    } else if (_selectedId != null &&
        _explicitlyClosedIds.contains(_selectedId)) {
      _selectedId = sessions.firstOrNull?.id;
      _follow = null;
      _closedSession = null;
    } else if (_selectedId == null &&
        _closedSession == null &&
        sessions.isNotEmpty) {
      _selectedId = sessions.first.id;
    }

    final follow = _follow;
    final followStale =
        follow != null && !follow.matchesIn(manager, workspaceId);

    final next = WorkbenchTerminalState(
      taskId: taskId,
      workspaceId: workspaceId,
      sessions: sessions,
      canExec: capability.canExec,
      unavailableReason: capability.unavailableReason,
      selectedSessionId: _selectedId,
      followTarget: follow,
      closedSession: _closedSession,
      isFollowStale: followStale,
      isCreating: _creating,
    );
    _previousActive = next.activeSession;
    return next;
  }

  void _publish() {
    final workspaceId = ref.read(agentTaskProvider(taskId))?.workspaceId ?? '';
    if (_lastWorkspaceId != workspaceId) {
      _resetForWorkspace(workspaceId);
    }
    final sessions = ref.read(agentTerminalSessionsProvider(taskId));
    final manager = ref.read(agentSessionPoolManagerProvider);
    final capability = sessions.isEmpty
        ? ref.read(agentTerminalCapabilityProvider(workspaceId))
        : (canExec: true, unavailableReason: null);
    state = _resolve(
      workspaceId: workspaceId,
      sessions: sessions,
      manager: manager,
      capability: capability,
    );
  }

  void selectSession(String sessionId) {
    _follow = null;
    _closedSession = null;
    _selectedId = sessionId;
    _publish();
  }

  void applyFocus(AgentTerminalFocusRequest request) {
    if (request.taskId != taskId || !request.fresh) return;
    _follow = request.target;
    _selectedId = request.target.session.id;
    _closedSession = null;
    _scheduleConsume(request);
    _publish();
  }

  void dismissClosedHistory() {
    if (_closedSession == null) return;
    _closedSession = null;
    _publish();
  }

  void markExplicitClose(String sessionId) {
    _explicitlyClosedIds.add(sessionId);
  }

  void setCreating(bool creating) {
    if (_creating == creating) return;
    _creating = creating;
    _publish();
  }

  /// 统一校验视图对 [session] 的写入与操作权限（输入、粘贴、关闭、中断均复核）。
  bool inScope(PooledWorkspaceSession session) {
    final currentWorkspace = ref.read(agentTaskProvider(taskId))?.workspaceId;
    if (currentWorkspace == null || currentWorkspace.isEmpty) return false;
    return session.belongsTo(taskId, currentWorkspace) &&
        identical(
          ref.read(agentSessionPoolManagerProvider).find(session.id),
          session,
        );
  }

  bool canWrite(PooledWorkspaceSession session) {
    final current = state;
    if (!inScope(session)) return false;
    if (current.selectedSessionId != session.id) return false;
    if (current.followTarget != null && !current.followTarget!.isCurrent) {
      return false;
    }
    return true;
  }
}
