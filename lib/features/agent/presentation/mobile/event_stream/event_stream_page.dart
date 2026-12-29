import 'package:aetherlink_perf/aetherlink_perf.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerPhase;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/app/di/message_selection_access.dart';
import 'package:aetherlink_flutter/app/router/app_router.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_compaction_progress.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_providers.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_task_runner.dart';
import 'package:aetherlink_flutter/features/agent/application/timeline_blocks.dart';
import 'package:aetherlink_flutter/features/agent/application/timeline_view.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_event.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_task.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/event_stream/browser_handoff_banner.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/event_stream/plan_panel.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/event_stream/tiles/agent_event_tile.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/event_stream/tiles/plan_ready_card.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/event_stream/tiles/work_segment_tile.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/event_stream/tiles/working_indicator_tile.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/widgets/agent_followup_panel.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/widgets/agent_input_bar.dart';
import 'package:aetherlink_flutter/shared/widgets/auto_scroll_controller.dart';
import 'package:aetherlink_flutter/shared/widgets/deferred_content.dart';
import 'package:aetherlink_flutter/shared/widgets/history_list.dart';
import 'package:aetherlink_flutter/shared/widgets/list_scroll_state.dart';
import 'package:aetherlink_flutter/shared/widgets/no_implicit_scroll_physics.dart';
import 'package:aetherlink_flutter/shared/widgets/llm_retry_notice.dart';
import 'package:aetherlink_flutter/shared/services/llm_auto_retry.dart';

/// 左页：事件流主视图（UI 稿 §4.1）——计划纪要条 + 时间线 + 底部输入区。
///
/// 粘底跟随（与聊天页同一套 [AutoScrollController] 状态机）：在底部时新事件
/// 自动跟随（布局期钉底，流式增长零延迟）；用户上滑立即解除跟随；滚回底部
/// 阈值内自动恢复。显式回底意图——进入页面、切换任务、用户发送——走
/// [AutoScrollController.pinToBottom]；解除跟随时右下角浮「回到最新」按钮。
class EventStreamPage extends ConsumerStatefulWidget {
  const EventStreamPage({required this.taskId, super.key});

  final String taskId;

  @override
  ConsumerState<EventStreamPage> createState() => _EventStreamPageState();
}

class _EventStreamPageState extends ConsumerState<EventStreamPage> {
  final _perfScroll = PerfActionTracker();

  /// 打开会话时先排的行数，约一屏多，分几帧排完（见 [_hiddenAfterFrame]）。钉底
  /// 会把首行到末行全部排版一遍，不限制行数的话，会话越长打开时卡得越久。
  static const int _kInitialRows = 12;

  /// 一行除文字以外的成本，与 [DeferredContentScheduler.frameBudget] 同一单位。
  /// 按这个数，几句话的短会话一帧就能排完，不会先出一半再往下挪。
  static const int _kRowCost = 200;

  /// 离顶部多近开始补。须小于列表的预排范围，补行时加载提示才已在布局里。
  static const double _kRevealThreshold = 200;

  final AutoFollowScrollController _scrollController =
      AutoFollowScrollController();
  late final AutoScrollController _autoScroll;

  /// 开头还没显示的块数；null = 下次构建时重新只取最近几行。
  int? _hiddenRows;

  /// 当前显示的第一块的键，补历史时以它为锚。
  String? _firstRowKey;
  ValueKey<String>? _historyAnchor;
  bool _revealScheduled = false;

  /// 前 [hidden] 块还没显示时，这一帧再往前显示几块，返回之后还剩多少没显示。
  /// 至少一块；一帧排不下的留给下一帧。
  static int _hiddenAfterFrame(List<TimelineBlock> blocks, int hidden) {
    var next = hidden;
    var cost = 0;
    while (next > 0 && hidden - next < _kInitialRows) {
      final text = switch (blocks[next - 1]) {
        SingleBlock(event: AssistantTextEvent(:final text)) => text.length,
        SingleBlock(event: UserMessageEvent(:final text)) => text.length,
        _ => 0,
      };
      cost += _kRowCost;
      // 更长的先占位，文字留到后面的帧。
      if (text <= DeferredContent.inlineCostThreshold) cost += text;
      if (next < hidden && cost > DeferredContentScheduler.frameBudget) break;
      next--;
    }
    return next;
  }

  int _windowStart(List<TimelineBlock> blocks) {
    if (blocks.isEmpty) return 0;
    final current = _hiddenRows;
    // 工作段收拢、回滚都会让块变少，起点越界时重新取最近几行。
    if (current != null && current < blocks.length) return current;
    return _hiddenRows = _hiddenAfterFrame(blocks, blocks.length);
  }

  /// 刚打开、第一屏还没排完。
  bool _isFilling(int total) => (_hiddenRows ?? 0) > total - _kInitialRows;

  /// 与聊天页同一套做法：记住补之前的第一行，补完它留在原处。
  void _maybeRevealMore() {
    if (_revealScheduled || _scrollController.positions.length != 1) return;
    final hidden = _hiddenRows ?? 0;
    final blocks = ref.read(agentTimelineProvider(widget.taskId)).blocks;
    if (hidden == 0 || hidden >= blocks.length) return;
    final filling = _isFilling(blocks.length);
    final position = _scrollController.position;
    if (!filling && position.extentBefore > _kRevealThreshold) return;
    _revealScheduled = true;
    final anchor = _firstRowKey;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          anchor == null ||
          _hiddenRows != hidden ||
          _firstRowKey != anchor ||
          _scrollController.positions.length != 1 ||
          (!filling &&
              _scrollController.position.extentBefore > _kRevealThreshold)) {
        _revealScheduled = false;
        return;
      }
      setState(() {
        _historyAnchor = ValueKey(anchor);
        _hiddenRows = _hiddenAfterFrame(blocks, hidden);
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _historyAnchor = null;
        _revealScheduled = false;
        // 补的行很矮或快速滑到顶时，可能没有下一次滚动通知。
        if (mounted) _maybeRevealMore();
      });
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// 「回到最新」按钮可见性（解除跟随时显示），随滚动通知刷新。
  bool _showJumpToLatest = false;

  /// 行组件缓存：块键 → (块内事件实例, 已建好的行组件)。事件实例未变
  /// （DAO 对未变行复用同一实例）就返回同一个 Widget 实例，Flutter 对
  /// identical 的子组件直接跳过重建——时间线有任何 delta 时只有真正变了
  /// 的那几行重建，而不是视口内所有行。
  final Map<String, (List<AgentEvent>, Widget)> _rowCache = {};

  Widget _rowFor(String key, TimelineBlock block) {
    final events = switch (block) {
      final SingleBlock b => [b.event],
      final SegmentBlock b => b.events,
    };
    final cached = _rowCache[key];
    if (cached != null && _sameEvents(cached.$1, events)) return cached.$2;
    final row = switch (block) {
      final SegmentBlock b => WorkSegmentTile(block: b, taskId: widget.taskId),
      final SingleBlock b => AgentEventTile(
        event: b.event,
        taskId: widget.taskId,
      ),
    };
    _rowCache[key] = (events, row);
    return row;
  }

  static bool _sameEvents(List<AgentEvent> a, List<AgentEvent> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i])) return false;
    }
    return true;
  }

  /// 上次键盘 inset，用于换算滚动补偿（与聊天页 bottomReserve 同一机制）。
  double _lastKeyboardInset = 0;

  @override
  void initState() {
    super.initState();
    _autoScroll = AutoScrollController(
      scrollController: _scrollController,
      isEnabled: () => true,
    );
    // 进入页面钉到底部（最新事件）。
    _autoScroll.pinToBottom();
  }

  @override
  void didUpdateWidget(covariant EventStreamPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.taskId != oldWidget.taskId) {
      _perfScroll.end(cancelled: true);
      _rowCache.clear();
      _hiddenRows = null;
      _historyAnchor = null;
      PerfMonitor.instance.resetPageContext(route: AppRouter.agentPath);
      _autoScroll.pinToBottom();
    }
  }

  @override
  void dispose() {
    _autoScroll.dispose();
    _scrollController.dispose();
    PerfMonitor.instance.resetPageContext(route: AppRouter.agentPath);
    resetHostScrolling(tracker: _perfScroll);
    super.dispose();
  }

  /// 回到最底部。已经翻上去的话先收回到最近几行，否则跳转时要把中间的内容
  /// 全部重新排一遍。
  void _returnToLatest() {
    if (!_autoScroll.isSticking) _hiddenRows = null;
    _autoScroll.pinToBottom();
  }

  void _syncJumpButton() {
    final show = !_autoScroll.isSticking;
    if (show == _showJumpToLatest) return;
    // 内容突然变短（切话题、回滚）时，布局途中也会收到滚动通知，那时不能
    // setState，等这一帧结束再同步。
    final binding = WidgetsBinding.instance;
    if (binding.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      binding.addPostFrameCallback((_) {
        if (mounted) _syncJumpButton();
      });
      return;
    }
    setState(() => _showJumpToLatest = show);
  }

  @override
  Widget build(BuildContext context) {
    PerfMonitor.instance.mark(PerfMarker.eventsBuild);
    // 用户发送或智能体提问 → 显式回底，确保交互卡立即进入视口。
    ref.listen(
      agentTimelineProvider(widget.taskId).select((v) => v.userInputCount),
      (prev, next) {
        if (prev != null && next > prev) _returnToLatest();
      },
    );

    final perfTags = ref.watch(
      agentTimelineProvider(widget.taskId)
          .select((v) => (v.blocks.length, v.hasLiveEvent)),
    );
    PerfMonitor.instance
      ..setMessages(perfTags.$1, route: AppRouter.agentPath)
      ..setStreaming(perfTags.$2, route: AppRouter.agentPath);

    // 键盘弹出/收起时 Scaffold 会缩放 body（adjustResize），普通列表锚点在
    // 顶部，视口底部内容会被键盘盖住。这里按 inset 变化量做同帧滚动补偿
    // （聊天页 bottomReserve 同一机制）：整体内容跟着键盘顶起/落下。
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    if ((keyboardInset - _lastKeyboardInset).abs() > 0.5) {
      _scrollController.pendingAdjust += keyboardInset - _lastKeyboardInset;
      _lastKeyboardInset = keyboardInset;
    }

    // 时间线推导（块/计划/等待指示）全部来自按任务缓存的增量折叠，
    // 每个事件 delta 只重算尾部未收尾段。
    final timeline = ref.watch(agentTimelineProvider(widget.taskId));
    final plan = timeline.latestPlan;
    final blocks = timeline.blocks;
    // 只取状态/模式：轮数、token 等高频写回不应重建整条时间线。
    final (status, mode) = ref.watch(
      agentTaskProvider(widget.taskId).select((t) => (t?.status, t?.mode)),
    );
    final showWorking =
        status == AgentTaskStatus.running && !timeline.hasLiveEvent;
    // Plan 模式收尾（方案已出完）→ 事件流末尾出「方案已就绪」卡，
    // 一键转 Code 继续执行（设计初稿 §七）。
    final showPlanReady =
        mode == AgentSessionMode.plan && status == AgentTaskStatus.done;
    final trailing = (showWorking ? 1 : 0) + (showPlanReady ? 1 : 0);
    // 行身份：块按事件 id 定键。工作段收拢 / 新事件插入时下标整体平移，
    // 不定键的话 Flutter 按下标复用 State，展开态 / 选区 / 延迟物化会
    // 「串」到相邻行上；findChildIndexCallback 让挪了位的行找回原 State。
    final hidden = _windowStart(blocks);
    final visible = hidden > 0 ? blocks.sublist(hidden) : blocks;
    final loader = hidden > 0 ? 1 : 0;
    final keys = [for (final b in visible) _blockKey(b)];
    _firstRowKey = keys.firstOrNull;
    final indexOfKey = <String, int>{
      for (var i = 0; i < keys.length; i++) keys[i]: i + loader,
      if (trailing > 0) _kTrailingKey: visible.length + loader,
    };
    if (hidden > 0) {
      // 最近几行还不够一屏时不会有滚动通知，排完主动查一次。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _maybeRevealMore();
      });
    }
    // 已不在时间线里的行（段收拢后被合并的单块等）出缓存，防无界增长。
    if (_rowCache.length > keys.length + 32) {
      _rowCache.removeWhere((k, _) => !indexOfKey.containsKey(k));
    }

    return Column(
      children: [
        if (plan != null)
          _TaskBuilder(
            taskId: widget.taskId,
            builder: (task) => PlanPanel(task: task, plan: plan),
          ),
        Expanded(
          child: Stack(
            children: [
              // 每条消息各自一个小 SelectionArea，点别处到不了持有选区的那块，
              // 这里统一在按下时清掉其他区域的残留选区（与聊天页同机制）。
              Listener(
                behavior: HitTestBehavior.translucent,
                onPointerDown: (event) =>
                    MessageSelectionArea.clearOutside(event.position),
                child: NotificationListener<ScrollNotification>(
                  onNotification: (n) {
                    reportHostScrolling(
                      n,
                      tracker: _perfScroll,
                      route: AppRouter.agentPath,
                      action: PerfAction.eventScroll,
                    );
                    _syncJumpButton();
                    if (n is ScrollUpdateNotification && n.depth == 0) {
                      _maybeRevealMore();
                    }
                    return false;
                  },
                  child: HistoryList(
                    historyAnchor: _historyAnchor,
                    controller: _scrollController,
                    // 拦截焦点 / showOnScreen 驱动的隐式滚动（与聊天页同机制）。
                    physics: const NoImplicitScrollPhysics(),
                    scrollCacheExtent: null,
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
                    itemCount: loader + visible.length + trailing,
                    findChildIndexCallback: (key) => key is ValueKey<String>
                        ? indexOfKey[key.value]
                        : null,
                    itemBuilder: (context, index) {
                      if (index < loader) {
                        return _HistoryLoadingRow(
                          visible: !_isFilling(blocks.length),
                        );
                      }
                      final i = index - loader;
                      return KeyedSubtree(
                        key: ValueKey<String>(
                          i >= visible.length ? _kTrailingKey : keys[i],
                        ),
                        child: i >= visible.length
                            ? (showPlanReady
                                  ? _TaskBuilder(
                                      taskId: widget.taskId,
                                      watchKey: (t) => (t.status, t.mode),
                                      builder: (task) =>
                                          PlanReadyCard(task: task),
                                    )
                                  : WorkingIndicatorTile(
                                      label: plan?.items
                                          .where(
                                            (it) =>
                                                it.status ==
                                                AgentPlanItemStatus.inProgress,
                                          )
                                          .firstOrNull
                                          ?.content,
                                    ))
                            : _rowFor(keys[i], visible[i]),
                      );
                    },
                  ),
                ),
              ),
              if (_showJumpToLatest)
                Positioned(
                  right: 12,
                  bottom: 12,
                  child: _JumpToLatestButton(
                    onTap: () {
                      setState(_returnToLatest);
                      _syncJumpButton();
                    },
                  ),
                ),
            ],
          ),
        ),
        _CompactionProgressBanner(taskId: widget.taskId),
        // 模型请求自动重试等待中：「网络中断，N 秒后重试（1/3）」。
        LlmRetryNotice(
          retryKey: agentLlmRetryKey(widget.taskId),
          margin: const EdgeInsets.fromLTRB(12, 0, 12, 4),
        ),
        // 智能体在内置浏览器里请你接手时：「去处理」直达那个标签。
        BrowserHandoffBanner(taskId: widget.taskId),
        _TaskBuilder(
          taskId: widget.taskId,
          watchKey: (t) => t.status,
          builder: (task) => AgentFollowupPanel(task: task),
        ),
        _TaskBuilder(
          taskId: widget.taskId,
          watchKey: (t) => (t.status, t.mode, t.workspaceId),
          builder: (task) => AgentInputBar(task: task),
        ),
      ],
    );
  }
}

/// 列表尾部（工作中指示 / 方案已就绪卡）的固定键。
const String _kTrailingKey = '__trailing__';

/// 时间线块的稳定键：单事件按事件 id；工作段按段首事件 id（段首在段
/// 收尾前后不变），加前缀避免与同一事件的单块键冲突。
String _blockKey(TimelineBlock block) => switch (block) {
  final SingleBlock b => 'e:${b.event.id}',
  final SegmentBlock b => 's:${b.events.first.id}',
};

/// 需要完整任务对象的子件各自订阅，任务字段刷新只重建它们自己。
///
/// [watchKey] 给出时只在这些字段变化时重建（轮数 / token / 耗时 / 摘要
/// 等运行中高频写回的字段不再重建输入栏等子件），构建时读取最新任务。
/// 子件里的操作回调须在触发时自己读最新任务，不能缓存这里传入的快照
/// 去 copyWith 写回（否则会用旧的轮数 / token 覆盖）。
class _TaskBuilder extends ConsumerWidget {
  const _TaskBuilder({
    required this.taskId,
    required this.builder,
    this.watchKey,
  });

  final String taskId;
  final Widget Function(AgentTask task) builder;
  final Object? Function(AgentTask task)? watchKey;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final key = watchKey;
    final AgentTask? task;
    if (key == null) {
      task = ref.watch(agentTaskProvider(taskId));
    } else {
      final present = ref.watch(
        agentTaskProvider(taskId).select((t) => t == null ? null : (key(t),)),
      );
      task = present == null ? null : ref.read(agentTaskProvider(taskId));
    }
    return task == null ? const SizedBox.shrink() : builder(task);
  }
}

/// 压缩实况条：压缩进行中（排队 / 生成摘要）时显示在输入区上方，
/// 可取消时附「取消」按钮（排队未开始→撤单；摘要生成中→丢弃
/// 结果不落库）。
class _CompactionProgressBanner extends ConsumerWidget {
  const _CompactionProgressBanner({required this.taskId});

  final String taskId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final run = ref.watch(
      agentCompactionProgressProvider.select((s) => s[taskId]),
    );
    if (run == null) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final label = run.phase == AgentCompactionPhase.queued
        ? '将在下一个安全点压缩上下文…'
        : '正在压缩上下文（生成摘要中）…';
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: scheme.primary,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          if (run.cancellable)
            TextButton(
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              onPressed: () => ref
                  .read(agentTaskRunnerProvider.notifier)
                  .cancelCompactNow(taskId),
              child: const Text('取消'),
            ),
        ],
      ),
    );
  }
}

/// 右下角浮动「回到最新」按钮（解除跟随时出现）。
/// 上面还有更早的内容没显示时的加载提示，往上翻会逐页补出。
class _HistoryLoadingRow extends StatelessWidget {
  const _HistoryLoadingRow({required this.visible});

  /// 刚打开时几帧就排完了，只占位不转圈，免得闪一下。
  final bool visible;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 12),
    child: Center(
      child: SizedBox.square(
        dimension: 16,
        child: visible ? const CircularProgressIndicator(strokeWidth: 2) : null,
      ),
    ),
  );
}

class _JumpToLatestButton extends StatelessWidget {
  const _JumpToLatestButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerHigh,
      elevation: 2,
      shape: const CircleBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Icon(
            Icons.arrow_downward_rounded,
            size: 20,
            color: scheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}
