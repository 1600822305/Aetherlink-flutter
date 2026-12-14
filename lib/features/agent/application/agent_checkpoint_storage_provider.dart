import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/app/di/agent_checkpoint_access.dart'
    show agentCheckpointStorageManagerProvider;
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_backend.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_models.dart';

/// 同时统计 Git 的工作区数上限（PRoot 每次 exec 都是一个新进程）。
const int _kGitConcurrency = 3;

/// 设置页单个工作区卡片的状态。
class CheckpointStorageEntry {
  const CheckpointStorageEntry({
    required this.summary,
    this.offline = false,
    this.gitMeasuring = false,
  });

  final CheckpointStorageSummary summary;

  /// 远程工作区未连接：Git 部分显示的是上次结果，点按才去连接统计。
  final bool offline;

  /// Git 部分正在统计。
  final bool gitMeasuring;

  CheckpointStorageEntry copyWith({
    CheckpointStorageSummary? summary,
    bool? offline,
    bool? gitMeasuring,
  }) => CheckpointStorageEntry(
    summary: summary ?? this.summary,
    offline: offline ?? this.offline,
    gitMeasuring: gitMeasuring ?? this.gitMeasuring,
  );
}

class CheckpointStorageState {
  const CheckpointStorageState({
    this.entries = const [],
    this.measuredAt,
    this.loaded = false,
    this.refreshing = false,
  });

  final List<CheckpointStorageEntry> entries;

  /// 当前展示数据的统计完成时间（缓存或本次）。
  final DateTime? measuredAt;

  /// 已有可展示的数据（缓存或工作区列表已读到）。
  final bool loaded;

  /// 后台正在刷新。
  final bool refreshing;

  List<CheckpointStorageSummary> get summaries => [
    for (final e in entries) e.summary,
  ];

  int get totalBytes => entries.fold(0, (s, e) => s + e.summary.totalBytes);

  bool get hasAnyData => entries.any((e) => e.summary.hasAnyData);

  CheckpointStorageState copyWith({
    List<CheckpointStorageEntry>? entries,
    DateTime? measuredAt,
    bool? loaded,
    bool? refreshing,
  }) => CheckpointStorageState(
    entries: entries ?? this.entries,
    measuredAt: measuredAt ?? this.measuredAt,
    loaded: loaded ?? this.loaded,
    refreshing: refreshing ?? this.refreshing,
  );
}

/// 检查点占用统计：先秒出上次结果，再后台并行逐个刷新。
///
/// 应用生命周期内常驻，重进设置页直接复用内存里的结果。
class AgentCheckpointStorageController
    extends Notifier<CheckpointStorageState> {
  Future<void>? _cacheLoad;
  Future<void>? _running;

  AgentCheckpointStorageManager get _manager =>
      ref.read(agentCheckpointStorageManagerProvider);

  @override
  CheckpointStorageState build() {
    _cacheLoad = _loadCache();
    return const CheckpointStorageState();
  }

  Future<void> _loadCache() async {
    CheckpointStorageSnapshot? snap;
    try {
      snap = await _manager.readCache();
    } catch (_) {}
    if (snap == null || state.loaded) return;
    state = state.copyWith(
      entries: [
        for (final s in snap.summaries) CheckpointStorageEntry(summary: s),
      ],
      measuredAt: snap.measuredAt,
      loaded: true,
    );
  }

  /// 刷新全部工作区；已在刷新时复用同一次。[deep] 为 true 时重新发现仓库。
  Future<void> refresh({bool deep = false}) =>
      _running ??= _refresh(deep).whenComplete(() => _running = null);

  Future<void> _refresh(bool deep) async {
    state = state.copyWith(refreshing: true);
    try {
      await _cacheLoad;
      List<CheckpointStorageWorkspace> workspaces;
      try {
        workspaces = await _manager.listWorkspaces();
      } catch (_) {
        workspaces = const [];
      }
      final previous = {
        for (final e in state.entries) e.summary.workspaceId: e.summary,
      };
      state = state.copyWith(
        loaded: true,
        entries: [
          for (final ws in workspaces)
            CheckpointStorageEntry(
              summary: () {
                final base =
                    (previous[ws.id] ?? CheckpointStorageSummary.empty(ws))
                        .withWorkspace(ws);
                return ws.canExec
                    ? base
                    : base.withGit(const CheckpointGitUsage());
              }(),
              offline: ws.canExec && ws.offline,
              gitMeasuring: ws.canExec && !ws.offline,
            ),
        ],
      );

      // 本地账本很快：全部并行先填上。
      await Future.wait([for (final ws in workspaces) _measureLedger(ws.id)]);
      // Git 限并发，谁先算完谁先回填；离线的远程工作区跳过。
      await _runPooled([
        for (final ws in workspaces)
          if (ws.canExec && !ws.offline) () => _measureGit(ws.id, deep: deep),
      ], _kGitConcurrency);

      state = state.copyWith(measuredAt: DateTime.now());
      await _persist();
    } finally {
      state = state.copyWith(refreshing: false);
    }
  }

  /// 单独统计一个工作区（离线卡片点按、清理后回填）。会按需建立连接。
  Future<void> measureWorkspace(String workspaceId) async {
    _update(workspaceId, (e) => e.copyWith(gitMeasuring: e.summary.canExec));
    await _measureLedger(workspaceId);
    final entry = _entry(workspaceId);
    if (entry != null && entry.summary.canExec) {
      await _measureGit(workspaceId);
    }
    await _persist();
  }

  Future<void> clearWorkspace(String workspaceId) async {
    await _manager.clearWorkspace(workspaceId);
    await measureWorkspace(workspaceId);
  }

  Future<void> clearAll() async {
    await _manager.clearAll();
    await _running;
    await refresh();
  }

  Future<void> _measureLedger(String workspaceId) async {
    try {
      final ledger = await _manager.measureLedger(workspaceId);
      _update(
        workspaceId,
        (e) => e.copyWith(summary: e.summary.withLedger(ledger)),
      );
    } catch (_) {}
  }

  Future<void> _measureGit(String workspaceId, {bool deep = false}) async {
    CheckpointGitUsage git;
    try {
      git = await _manager.measureGit(workspaceId, deep: deep);
    } catch (e) {
      git = CheckpointGitUsage(error: '$e');
    }
    _update(
      workspaceId,
      (e) => e.copyWith(
        summary: e.summary.withGit(git),
        gitMeasuring: false,
        offline: false,
      ),
    );
  }

  CheckpointStorageEntry? _entry(String workspaceId) => state.entries
      .where((e) => e.summary.workspaceId == workspaceId)
      .firstOrNull;

  void _update(
    String workspaceId,
    CheckpointStorageEntry Function(CheckpointStorageEntry) change,
  ) {
    state = state.copyWith(
      entries: [
        for (final e in state.entries)
          e.summary.workspaceId == workspaceId ? change(e) : e,
      ],
    );
  }

  Future<void> _persist() async {
    try {
      await _manager.writeCache(
        CheckpointStorageSnapshot(
          measuredAt: state.measuredAt ?? DateTime.now(),
          summaries: state.summaries,
        ),
      );
    } catch (_) {}
  }
}

Future<void> _runPooled(List<Future<void> Function()> jobs, int limit) async {
  var next = 0;
  Future<void> worker() async {
    while (next < jobs.length) {
      final job = jobs[next++];
      await job();
    }
  }

  await Future.wait([
    for (var i = 0; i < math.min(limit, jobs.length); i++) worker(),
  ]);
}

final agentCheckpointStorageControllerProvider =
    NotifierProvider<AgentCheckpointStorageController, CheckpointStorageState>(
      AgentCheckpointStorageController.new,
    );
