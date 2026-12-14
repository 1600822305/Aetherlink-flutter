import 'dart:async';

import 'package:aetherlink_browser/aetherlink_browser.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/features/agent/application/agent_task_providers.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_task_runner.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_task.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/browser/browser_agent_activity.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/browser/browser_tool.dart';

/// 智能体 ↔ 内置浏览器的交接桥（组装根，agent 与 browser 互不直接引用）。
///
/// 智能体的浏览器会话 id 形如 `<任务 id>::<会话>`（见 `agent_runtime_access`
/// 的 browserScope）。这里监听会话控制权变化：
/// - 智能体交给用户（delegatedToUser）→ 出现在 [state]，话题页据此弹横幅；
/// - 用户点「交回」→ 自动给所属话题发一条消息，智能体接着做，用户不用再
///   回对话手动说"好了"。用户只是自己接管又交回、且接管时智能体并没在跑，
///   就不打扰它。
class AgentBrowserHandoff {
  const AgentBrowserHandoff({
    required this.sessionId,
    required this.taskId,
    required this.title,
    this.note,
  });

  final String sessionId;

  /// 所属话题（子代理的会话归到父话题，横幅显示在用户看得到的那页）。
  final String taskId;
  final String title;
  final String? note;

  @override
  bool operator ==(Object other) =>
      other is AgentBrowserHandoff &&
      other.sessionId == sessionId &&
      other.taskId == taskId &&
      other.title == title &&
      other.note == note;

  @override
  int get hashCode => Object.hash(sessionId, taskId, title, note);
}

/// 打开内置浏览器并直接定位到某个会话（路由 extra）。
class BrowserSessionTarget {
  const BrowserSessionTarget(this.sessionId);

  final String sessionId;
}

/// 用户交回后自动发给智能体的消息。它会作为用户消息出现在时间线里，所以
/// 用用户的口吻；括号里给模型的操作提示。
String agentBrowserResumeMessage(String title, String sessionLabel) =>
    '我已在内置浏览器处理完，把「$title」交回给你了，请继续。'
    '（先用 browser_take_over 确认 session「$sessionLabel」的控制权并重新快照）';

/// 控制权从 [before] 变成 [now] 时，要不要叫醒智能体继续。
///
/// 只有回到智能体手里才可能叫醒：它主动交给用户的（delegatedToUser）一定
/// 叫；用户自己接管的，只在接管时它正在跑（操作被拒、多半已停）才叫——
/// 用户闲着时点进去玩一下再交回，不该凭空让它开始干活。
bool shouldResumeAgent(
  SessionOwnership before,
  SessionOwnership now, {
  required bool claimedWhileRunning,
}) {
  if (now != SessionOwnership.agent || before == now) return false;
  return before == SessionOwnership.delegatedToUser || claimedWhileRunning;
}

final agentBrowserHandoffsProvider =
    NotifierProvider<AgentBrowserHandoffs, List<AgentBrowserHandoff>>(
      AgentBrowserHandoffs.new,
    );

class AgentBrowserHandoffs extends Notifier<List<AgentBrowserHandoff>> {
  BrowserSessionManager? _manager;
  final Map<String, SessionOwnership> _last = {};

  /// 用户接管时智能体正在跑的会话：交回时要叫醒它（它的操作刚被拒过）。
  final Set<String> _claimedWhileRunning = {};

  @override
  List<AgentBrowserHandoff> build() {
    final manager = _manager = sharedBrowserManager();
    manager.addListener(_onSessionsChanged);
    ref.onDispose(() => manager.removeListener(_onSessionsChanged));
    // 话题列表异步水合 / 增删后，交接横幅要能找到（或不再找到）所属话题。
    ref.listen(agentTasksProvider, (_, _) {
      final next = _pending(manager);
      if (!_sameList(next, state)) state = next;
    });
    for (final info in manager.sessionInfos) {
      _last[info.id] = info.ownership;
    }
    return _pending(manager);
  }

  void _onSessionsChanged() {
    final manager = _manager;
    if (manager == null) return;
    final infos = manager.sessionInfos;
    final alive = <String>{};
    for (final info in infos) {
      alive.add(info.id);
      final before = _last[info.id];
      final now = info.ownership;
      _last[info.id] = now;
      if (before == null || before == now) continue;
      if (now == SessionOwnership.user && before == SessionOwnership.agent) {
        final task = _ownerOf(info.id);
        if (task != null && _isRunning(task)) {
          _claimedWhileRunning.add(info.id);
        }
      } else if (now == SessionOwnership.agent) {
        final claimed = _claimedWhileRunning.remove(info.id);
        if (shouldResumeAgent(before, now, claimedWhileRunning: claimed)) {
          unawaited(_resume(manager, info.id));
        }
      }
    }
    _last.removeWhere((id, _) => !alive.contains(id));
    _claimedWhileRunning.retainAll(alive);
    final next = _pending(manager);
    if (!_sameList(next, state)) state = next;
  }

  Future<void> _resume(BrowserSessionManager manager, String sessionId) async {
    final task = _ownerOf(sessionId);
    if (task == null) return;
    final text = agentBrowserResumeMessage(
      _titleOf(manager, sessionId),
      browserSessionLabel(sessionId),
    );
    try {
      await ref
          .read(agentTaskRunnerProvider.notifier)
          .sendMessage(task, text, queued: _isRunning(task));
    } catch (_) {
      // 话题已删除或工作区已换绑：没有可续跑的对象，静默放弃。
    }
  }

  List<AgentBrowserHandoff> _pending(BrowserSessionManager manager) => [
    for (final info in manager.sessionInfos)
      if (info.ownership == SessionOwnership.delegatedToUser)
        if (_ownerOf(info.id) case final task?)
          AgentBrowserHandoff(
            sessionId: info.id,
            taskId: task.id,
            title: _titleOf(manager, info.id),
            note: info.handOffNote,
          ),
  ];

  /// 会话所属的顶层话题；不是智能体话题的会话（用户标签、聊天）返回 null。
  AgentTask? _ownerOf(String sessionId) {
    final scope = browserSessionScope(sessionId);
    if (scope == null) return null;
    final tasks = ref.read(agentTasksProvider);
    final task = tasks.where((t) => t.id == scope).firstOrNull;
    if (task == null || !task.isSubtask) return task;
    return tasks.where((t) => t.id == task.parentTaskId).firstOrNull ?? task;
  }

  bool _isRunning(AgentTask task) =>
      ref.read(agentTaskRunnerProvider).contains(task.id);

  static String _titleOf(BrowserSessionManager manager, String sessionId) {
    final session = manager.peekSession(sessionId);
    final title = session is HeadlessBrowserSession ? session.lastTitle : null;
    if (title != null && title.isNotEmpty) return title;
    final host = Uri.tryParse(manager.lastUrlOf(sessionId) ?? '')?.host ?? '';
    return host.isEmpty ? '网页' : host;
  }

  static bool _sameList(
    List<AgentBrowserHandoff> a,
    List<AgentBrowserHandoff> b,
  ) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
