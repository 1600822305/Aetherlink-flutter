import 'dart:io';

import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'package:aetherlink_flutter/app/di/agent_checkpoint_access.dart';
import 'package:aetherlink_flutter/app/di/agent_data_access.dart';
import 'package:aetherlink_flutter/app/di/agent_terminal_access.dart';
import 'package:aetherlink_flutter/app/di/app_settings_access.dart';
import 'package:aetherlink_flutter/app/di/workspace_access.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_seed_providers.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_task_runner.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/agent_approval_registry.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_event.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_profile.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_task.dart';

part 'agent_task_providers.g.dart';

/// 删除工具大输出的落盘文件（删任务/回滚截断时防孤儿文件堆积）。
Future<void> deleteAgentOverflowFile(String? path) async {
  if (path == null || path.isEmpty) return;
  try {
    final file = File(path);
    if (await file.exists()) await file.delete();
  } catch (_) {}
}

/// 没绑定工作区的话题显示的工作区名。
const String kUnboundWorkspaceName = '未绑定工作区';

/// last-active 持久化键（架构稿 §三：agent 模式重启 → 恢复上次所在的
/// 话题）。
const String kLastActiveAgentTaskKey = 'agent_last_task';

/// 全部话题（drift 持久化）：冷启动从库 hydrate，重命名/删除写穿；
/// 删话题联动删其事件流（DAO 事务内完成）。
@Riverpod(keepAlive: true)
class AgentTasks extends _$AgentTasks {
  /// 已删除任务的 tombstone：引擎/后台子代理的晚到写回不能把
  /// 删掉的任务行重新插回。
  final Set<String> _removed = {};
  final Set<String> _removedProfiles = {};
  final Set<String> _rebinding = {};

  bool _isRemoved(AgentTask task) =>
      _removed.contains(task.id) ||
      _removedProfiles.contains(task.profileId) ||
      (task.isSubtask && _removed.contains(task.parentTaskId));

  bool acceptsSubmission(AgentTask task) =>
      !_rebinding.contains(task.id) &&
      !_isRemoved(task) &&
      state.any((t) => t.id == task.id && t.workspaceId == task.workspaceId);

  @override
  List<AgentTask> build() {
    _hydrate();
    return const [];
  }

  Future<void> _hydrate() async {
    await ref.read(agentSeedProvider.future);
    final dao = ref.read(agentDaoProvider);
    // 对照 tombstone：hydrate 窗口内已被删除的任务不再合并回来。
    final tasks = [
      for (final t in await dao.getAllTasks())
        if (!_isRemoved(t)) t,
    ];
    // 恢复语义（循环设计稿 L7）：上次进程死亡时仍 running 或
    // waitingApproval（审批注册表随进程丢失，卡片已无法响应）的任务
    // 标 paused，用户一键「继续」重放续跑；半途工具由引擎按失败回填，
    // 待审批工具续跑时由模型重新发起并重过审批。
    final recovered = [
      for (final t in tasks)
        t.status == AgentTaskStatus.running ||
                t.status == AgentTaskStatus.waitingApproval
            ? t.copyWith(
                status: AgentTaskStatus.paused,
                lastEventSummary: '进程中断，可继续',
              )
            : t,
    ];
    for (var i = 0; i < tasks.length; i++) {
      if (identical(tasks[i], recovered[i])) continue;
      // 恢复写库前重验：行仍存在、未被删除且 updatedAt 未前进
      //（引擎/用户已更新过的不覆盖）。
      if (_isRemoved(tasks[i])) continue;
      final row = await dao.getTask(tasks[i].id);
      if (!ref.mounted) return;
      if (row == null ||
          _isRemoved(tasks[i]) ||
          row.updatedAt.isAfter(tasks[i].updatedAt)) {
        continue;
      }
      await dao.upsertTask(recovered[i]);
    }
    if (!ref.mounted) return;
    // hydrate 窗口内用户已创建/更新的任务优先（按 updatedAt 新者胜），
    // 不被整表读回结果覆盖。
    final existing = state;
    state = [
      for (final t in recovered)
        if (!_isRemoved(t))
          existing
                  .where(
                    (e) => e.id == t.id && e.updatedAt.isAfter(t.updatedAt),
                  )
                  .firstOrNull ??
              t,
      for (final e in existing)
        if (!recovered.any((t) => t.id == e.id)) e,
    ];
  }

  /// 新增或按 id 覆盖一个话题（引擎写回/新建任务共用），写穿到库
  /// 并等待落库完成（保证状态迁移的落库顺序，失败向上抛）。
  Future<void> apply(AgentTask task) async {
    if (_removed.contains(task.id)) return;
    if (_isRemoved(task)) {
      throw const WorkspaceSessionException('智能体或父任务已删除，不能再创建话题');
    }
    final index = state.indexWhere((t) => t.id == task.id);
    // 启动任务前的异步准备可能跨过改绑。旧快照不能把任务写回原工作区。
    if (_rebinding.contains(task.id) ||
        (index >= 0 && state[index].workspaceId != task.workspaceId)) {
      throw const WorkspaceSessionException('话题工作区正在切换或已变化，请重新操作');
    }
    state = [
      for (var i = 0; i < state.length; i++)
        if (i == index) task else state[i],
      if (index < 0) task,
    ];
    await ref.read(agentDaoProvider).upsertTask(task);
  }

  /// 草稿变成运行态会卸载输入框，必须先把消息和任务一起提交成功。
  Future<void> commitSubmission(
    AgentTask task, [
    Future<void> Function()? append,
  ]) async {
    final dao = ref.read(agentDaoProvider);
    void validate() {
      if (!acceptsSubmission(task)) {
        throw const WorkspaceSessionException('话题已删除或工作区已变化，请重新操作');
      }
    }

    validate();
    await dao.transaction(() async {
      if (append != null) await append();
      validate();
      await dao.upsertTask(task);
      validate();
    });
    validate();
    state = [for (final item in state) item.id == task.id ? task : item];
  }

  Future<void> rename(String taskId, String title) async {
    state = [
      for (final t in state)
        if (t.id == taskId) t.copyWith(title: title) else t,
    ];
    final renamed = state.where((t) => t.id == taskId).firstOrNull;
    if (renamed != null) {
      await ref.read(agentDaoProvider).upsertTask(renamed);
    }
  }

  /// 用户确认只覆盖当时列出的执行，期间换代的命令由会话池拒绝关闭。
  Future<void> updateWorkspace(
    String taskId,
    String workspaceId,
    String workspaceName, {
    required String expectedWorkspaceId,
    required Future<bool> Function(List<String> commands) confirmStop,
  }) async {
    if (workspaceId == expectedWorkspaceId) return;
    AgentTask validate() {
      final task = state.where((t) => t.id == taskId).firstOrNull;
      if (task == null ||
          _isRemoved(task) ||
          task.workspaceId != expectedWorkspaceId) {
        throw const WorkspaceSessionException('话题已删除或工作区已变化，请重新选择');
      }
      if ((task.isActive && task.status != AgentTaskStatus.paused) ||
          ref.read(agentTaskRunnerProvider).contains(taskId) ||
          ref.read(agentTaskRunnerProvider.notifier).isPreparing(taskId)) {
        throw const WorkspaceSessionException('任务进行中，先暂停或完成后再切换工作区');
      }
      if (workspaceId.isNotEmpty &&
          !ref
              .read(recentWorkspacesViewProvider)
              .any((w) => w.id == workspaceId)) {
        throw const WorkspaceSessionException('目标工作区已移除，请重新选择');
      }
      return task;
    }

    validate();
    final manager = ref.read(agentSessionPoolManagerProvider);
    final executions = <String, String>{};
    final commands = <String>[];
    for (final session in manager.taskSessions(taskId, expectedWorkspaceId)) {
      if (!session.busy && !session.hasUserInput) continue;
      executions[session.id] = session.confirmationId;
      final summary = session.currentCommand ?? '有手动输入，可能仍有程序运行';
      final label = session.id == session.name
          ? session.id
          : '${session.name}（${session.id}）';
      commands.add('$label · $summary');
    }
    if (commands.isNotEmpty) {
      if (!await confirmStop(commands)) return;
      validate();
    }
    if (!_rebinding.add(taskId)) {
      throw const WorkspaceSessionException('话题正在切换工作区，请稍后再试');
    }
    var binding = expectedWorkspaceId;
    try {
      await manager.releaseTask(
        taskId,
        expectedWorkspaceId,
        deleting: false,
        confirmedExecutions: executions,
      );
      final updated = validate().copyWith(
        workspaceId: workspaceId,
        workspaceName: workspaceName,
        updatedAt: DateTime.now(),
      );
      await ref.read(agentDaoProvider).upsertTask(updated);
      if (_isRemoved(updated)) return;
      binding = workspaceId;
      ref.read(agentApprovalRegistryProvider.notifier).clearTaskGrace(taskId);
      state = [
        for (final task in state)
          if (task.id == taskId) updated else task,
      ];
    } finally {
      _rebinding.remove(taskId);
      if (!_removed.contains(taskId)) manager.resumeTask(taskId, binding);
    }
  }

  /// 智能体换绑工作区后，让还没开始的话题跟着换：工作区在建话题时就定下
  /// 了，不跟着换的话，发第一条消息时用的还是旧工作区。
  ///
  /// 单独换过工作区的话题不动；终端里有命令或手动输入的也不动，不能替用户
  /// 决定关掉它们。
  Future<void> followProfileWorkspace(
    AgentProfile previous,
    AgentProfile profile,
  ) async {
    final from = previous.workspaceId ?? '';
    final drafts = [
      for (final t in state)
        if (t.profileId == profile.id &&
            t.status == AgentTaskStatus.draft &&
            t.workspaceId == from)
          t.id,
    ];
    for (final id in drafts) {
      try {
        await updateWorkspace(
          id,
          profile.workspaceId ?? '',
          profile.workspaceName ?? kUnboundWorkspaceName,
          expectedWorkspaceId: from,
          confirmStop: (_) async => false,
        );
      } on WorkspaceSessionException {
        // 话题正好在启动、删除或切换工作区，以那边的结果为准。
      }
    }
  }

  /// 固定/取消固定（对齐聊天 TopicsController.togglePin），写穿到库。
  Future<void> togglePin(String taskId) async {
    state = [
      for (final t in state)
        if (t.id == taskId) t.copyWith(pinned: !t.pinned) else t,
    ];
    final toggled = state.where((t) => t.id == taskId).firstOrNull;
    if (toggled != null) {
      await ref.read(agentDaoProvider).upsertTask(toggled);
    }
  }

  /// 删话题级联删其派生的子任务（子代理隐藏话题），并清理
  /// 各自事件引用的大输出落盘文件。
  Future<void> remove(String taskId) async {
    await _removeTasks(
      state.where((t) => t.id == taskId || t.parentTaskId == taskId).toList(),
    );
  }

  /// 删除某智能体下的全部话题（删除智能体时联动）。
  Future<void> removeByProfile(String profileId) async {
    _removedProfiles.add(profileId);
    await _removeTasks(
      state.where((t) => t.profileId == profileId).toList(),
      profileId: profileId,
    );
  }

  Future<void> _removeTasks(
    List<AgentTask> removedTasks, {
    String? profileId,
  }) async {
    final runner = ref.read(agentTaskRunnerProvider.notifier);
    final manager = ref.read(agentSessionPoolManagerProvider);
    _removed.addAll(removedTasks.map((t) => t.id));
    for (final t in removedTasks) {
      runner.forceStop(t.id);
    }
    final releasing = Future.wait([
      for (final t in removedTasks)
        manager.releaseTask(t.id, t.workspaceId, deleting: true),
    ]);
    state = [
      for (final task in state)
        if (!_removed.contains(task.id)) task,
    ];
    await releasing;
    final cleanupItems =
        <
          ({
            String taskId,
            String? workspaceId,
            Iterable<String> knownRepoRoots,
          })
        >[];
    for (final t in removedTasks) {
      final knownRoots = await _deleteOverflowFilesAndCollectRepos(t.id);
      cleanupItems.add((
        taskId: t.id,
        workspaceId: t.workspaceId.isEmpty ? null : t.workspaceId,
        knownRepoRoots: knownRoots,
      ));
      if (profileId == null) await ref.read(agentDaoProvider).deleteTask(t.id);
    }
    if (profileId != null) {
      await ref.read(agentDaoProvider).deleteTasksByProfile(profileId);
    }
    await cleanupAgentCheckpointTasks(ref, cleanupItems);
  }

  Future<Set<String>> _deleteOverflowFilesAndCollectRepos(String taskId) async {
    final roots = <String>{};
    try {
      final events = await ref.read(agentDaoProvider).getEvents(taskId);
      for (final e in events) {
        if (e is ToolCallEvent) {
          await deleteAgentOverflowFile(e.resultOverflowPath);
          await deleteAgentOverflowFile(e.imagePath);
          await deleteAgentOverflowFile(e.previewPath);
        } else if (e is CheckpointEvent) {
          for (final root in e.commits.keys) {
            if (root.isNotEmpty) roots.add(root);
          }
        }
      }
    } catch (_) {}
    return roots;
  }
}

/// 某话题的事件流：drift 事件表实时 watch（append 即推增量）。
@riverpod
Stream<List<AgentEvent>> agentTaskEvents(Ref ref, String taskId) async* {
  await ref.watch(agentSeedProvider.future);
  yield* ref.watch(agentDaoProvider).watchEvents(taskId);
}

/// 当前选中的话题 id（null = 该智能体下还没有/未选话题，主界面显示空态）；
/// 冷启动从 KV 恢复，切换写穿。
@Riverpod(keepAlive: true)
class SelectedAgentTaskId extends _$SelectedAgentTaskId {
  @override
  String? build() {
    _hydrate();
    return null;
  }

  bool _userSelected = false;

  Future<void> _hydrate() async {
    final stored = await ref
        .read(appSettingsStoreProvider)
        .getSetting(kLastActiveAgentTaskKey);
    if (stored == null || stored.isEmpty) return;
    // 先等话题列表 hydrate 完再验存在性，避免和空列表竞态误判。
    await ref.read(agentSeedProvider.future);
    final tasks = await ref.read(agentDaoProvider).getAllTasks();
    if (!_userSelected && tasks.any((t) => t.id == stored)) {
      state = stored;
    }
  }

  void select(String? id) {
    _userSelected = true;
    state = id;
    ref
        .read(appSettingsStoreProvider)
        .saveSetting(kLastActiveAgentTaskKey, id ?? '');
  }
}
