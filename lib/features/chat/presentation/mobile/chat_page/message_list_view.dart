import 'package:aetherlink_perf/aetherlink_perf.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent, ScrollDirection;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:scrollview_observer/scrollview_observer.dart';

import 'package:aetherlink_flutter/app/router/app_router.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_controller.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_nav_providers.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_state.dart';
import 'package:aetherlink_flutter/features/chat/application/message_selection_controller.dart';
import 'package:aetherlink_flutter/features/chat/application/sidebar/sidebar_settings_controller.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_role.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/sidebar_settings.dart';
import 'package:aetherlink_flutter/features/chat/presentation/mobile/chat_page/deferred_bubble.dart';
import 'package:aetherlink_flutter/features/chat/presentation/mobile/chat_page/message_list_states.dart';
import 'package:aetherlink_flutter/features/chat/presentation/mobile/chat_page/message_row_decorations.dart';
import 'package:aetherlink_flutter/shared/widgets/list_scroll_state.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/blocks/message_selection_area.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/chat_message_bubble.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/chat_navigation.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/multi_model/multi_model_message_group.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/plain_style_message.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/system_prompt_bubble.dart';
import 'package:aetherlink_flutter/shared/widgets/auto_scroll_controller.dart';
import 'package:aetherlink_flutter/shared/widgets/deferred_content.dart';
import 'package:aetherlink_flutter/shared/widgets/history_list.dart';
import 'package:aetherlink_flutter/shared/widgets/no_implicit_scroll_physics.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/blocks/html_preview/html_version_scope.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/blocks/html_preview/html_versions.dart';

/// The scrollable message region. Reflects the real read provider: loading →
/// spinner, failure → error notice, empty → empty state, and a list of message
/// bubbles otherwise.
class ChatMessageList extends ConsumerWidget {
  const ChatMessageList({
    super.key,
    this.showSystemPromptBubble = false,
    this.bottomReserve = 0,
    this.isSelecting = false,
  });

  /// Whether the system-prompt bubble shows at the top of the list (it scrolls
  /// with the messages, like the web original — never selectable).
  final bool showSystemPromptBubble;

  /// Extra bottom padding so the list's tail clears the composer floating over
  /// it (the composer's measured height; see `_ChatBodyState`).
  final double bottomReserve;

  final bool isSelecting;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Initial load / failure depend only on the async phase, never on content,
    // so the spinner/error states never rebuild while a reply streams in.
    final hasValue = ref.watch(
      chatControllerProvider.select((a) => a.hasValue),
    );
    if (!hasValue) {
      PerfMonitor.instance.setMessages(0, route: AppRouter.chatPath);
      final error = ref.watch(chatControllerProvider.select((a) => a.error));
      return error != null
          ? ChatErrorNotice(error: error)
          : const Center(child: CircularProgressIndicator());
    }

    // Subscribe to message *order* only (ids joined into one key string) so this
    // list rebuilds when a message is added/removed/reordered — but NOT when an
    // existing message's content streams in. Each bubble watches its own view by
    // id, so a streaming token rebuilds only the affected bubble, not the list.
    final orderKey = ref.watch(chatControllerProvider.select(_messageOrderKey));
    if (orderKey.isEmpty) {
      PerfMonitor.instance.setMessages(0, route: AppRouter.chatPath);
      return ChatEmptyState(
        showSystemPromptBubble: showSystemPromptBubble && !isSelecting,
        bottomReserve: bottomReserve,
      );
    }
    final rows = <List<String>>[
      for (final row in orderKey.split('\u0000')) row.split(','),
    ];
    return HtmlVersionScope(
      // 点开 HTML 预览时才读一次当前对话，不订阅、不随流式重建。
      load: () => collectHtmlVersions(
        ref.read(chatControllerProvider).value?.messages ?? const [],
        detectBareDocuments: ref
            .read(sidebarSettingsControllerProvider)
            .htmlDetectBareDocuments,
      ),
      child: ChatMessageListView(
        rows,
        showSystemPromptBubble: showSystemPromptBubble && !isSelecting,
        bottomReserve: bottomReserve,
        isSelecting: isSelecting,
      ),
    );
  }
}

/// Encodes the conversation's render *rows* into a single string so Riverpod's
/// `select` dedup short-circuits in-place content updates (streaming) — the key
/// changes only when the set/order/grouping of messages changes.
///
/// Rows are separated by `\u0000`; a row's member ids by `,`. Consecutive
/// assistant siblings sharing one `siblingsGroupId (>0)` and `askId` collapse
/// into a single multi-member row (the 对比 group); every other message is its
/// own single-member row.
String _messageOrderKey(AsyncValue<ChatState> async) {
  final messages = async.value?.messages;
  if (messages == null || messages.isEmpty) return '';
  final rows = <String>[];
  var i = 0;
  while (i < messages.length) {
    final m = messages[i];
    if (m.role == MessageRole.assistant &&
        m.siblingsGroupId > 0 &&
        m.askId != null) {
      final members = <String>[];
      while (i < messages.length) {
        final n = messages[i];
        if (n.role == MessageRole.assistant &&
            n.siblingsGroupId == m.siblingsGroupId &&
            n.askId == m.askId) {
          members.add(n.id);
          i++;
        } else {
          break;
        }
      }
      rows.add(members.join(','));
    } else {
      rows.add(m.id);
      i++;
    }
  }
  return rows.join('\u0000');
}

/// One bubble per message (M4.2.1). Each [ChatMessageBubble] reads its own
/// `main_text` blocks through the real provider and aligns by role. With a
/// fresh database this list is empty, so the empty state shows instead.
///
/// 自动下滑 (设置 tab 常规设置 → [SidebarSettings.autoScrollToBottom]) lives in
/// [AutoScrollController] (the port of the web `ChatScrollController`); this
/// widget only owns the [AutoFollowScrollController] and tells the state
/// machine which message change is an explicit pin:
/// * initial entry / switching topics (first-message id changes) / the user
///   sending (message count grows) → [AutoScrollController.pinToBottom].
/// In-place growth such as streaming needs nothing here — the custom
/// [AutoFollowScrollController] follows it during layout when sticking.
class ChatMessageListView extends ConsumerStatefulWidget {
  const ChatMessageListView(
    this.rows, {
    super.key,
    this.showSystemPromptBubble = false,
    this.bottomReserve = 0,
    this.isSelecting = false,
  });

  /// Render rows of the current conversation: a single-element row is one
  /// message, a multi-element row is a multi-model 对比 group. Each bubble watches
  /// its own [ChatMessageView] by id, so streaming content rebuilds only that
  /// bubble — never this whole list.
  final List<List<String>> rows;

  /// Renders the system-prompt bubble as the first (scrolling) list item, like
  /// the web original, instead of pinning it above the list.
  final bool showSystemPromptBubble;

  /// Reserves room under the last bubble for the composer floating over the
  /// list (mirrors the original `messageContainer` `paddingBottom`).
  final double bottomReserve;

  final bool isSelecting;

  @override
  ConsumerState<ChatMessageListView> createState() =>
      _ChatMessageListViewState();
}

class _ChatMessageListViewState extends ConsumerState<ChatMessageListView> {
  final _perfScroll = PerfActionTracker();

  /// Rows rendered when entering a topic (kelivo's initial history window).
  /// Entering pins to the bottom, which lays the list out from the top — so
  /// the very first frame pays for every row it can reach. Windowing caps
  /// that first-frame build to the most recent rows; older history is
  /// revealed page-by-page as the user scrolls near the top.
  static const int _kInitialWindowRows = 30;

  /// 单帧最多新增的行数。进入话题时还受 [DeferredContentScheduler.frameBudget]
  /// 限制（见 [_hiddenAfterFrame]）；翻页需要在绘制前测量新增行，只按行数算。
  static const int _kRowsPerFrame = 8;

  static const int _kNavigationPageRows = 30;

  /// Distance (px) from the top that triggers revealing another page.
  static const double _kRevealThreshold = 200;

  final AutoFollowScrollController _scrollController =
      AutoFollowScrollController();
  late final ListObserverController _observerController;
  late final AutoScrollController _autoScroll;

  /// Chained anchor for 上一条/下一条 (kelivo's `_lastJumpUserMessageId`
  /// pattern): the row index the last jump landed on. Consecutive taps step
  /// from here directly — no per-tap viewport observation (cheaper, no jank
  /// from a forced observe pass) and immune to the landing position being
  /// clamped near the list's ends. Cleared as soon as the user scrolls.
  int? _navAnchorIndex;

  /// QQ's `getExtraLayoutSpace` pattern: the enlarged cache extent is only
  /// engaged while a navigation jump is in flight (so the glide path is
  /// pre-built), and released back to the framework default afterwards —
  /// off-viewport layout work and memory stay small during normal use.
  bool _navCacheBoost = false;

  /// Leading rows of the conversation currently *not* rendered (the hidden
  /// history window). Always indexes into [widget.rows] space.
  int _hiddenRowCount = 0;
  bool _revealScheduled = false;
  ValueKey<String>? _historyAnchor;

  /// 已建好的行，外观参数不变就复用同一个 widget 实例。看过的行都被
  /// [KeepAliveItem] 留在树上，列表每次重建（键盘、输入框换行、翻页、新消息）
  /// 都会逐行重新 build；实例相同时 Flutter 会跳过整棵子树。
  final Map<String, (Object, Widget)> _rowCache = {};

  /// Frame-by-frame expansion of the entry window (see [_hiddenAfterFrame]).
  bool _ramping = false;
  int _rampTargetHidden = 0;

  int get _effectiveHiddenRows => _hiddenRowCount.clamp(0, widget.rows.length);

  /// The system-prompt bubble is only the first item once the full history is
  /// revealed — it belongs at the very top of the conversation.
  int get _headerCount =>
      widget.showSystemPromptBubble && _effectiveHiddenRows == 0 ? 1 : 0;

  /// A slim spinner row sits above the window while history is still hidden
  /// (loaded on scroll), WeChat-style. Mutually exclusive with [_headerCount]
  /// (the prompt bubble only shows once everything is revealed).
  /// A short topic still ramping in has nothing left to load, so no spinner.
  int get _loaderCount =>
      _effectiveHiddenRows > 0 && !(_ramping && _rampTargetHidden == 0) ? 1 : 0;

  @override
  void initState() {
    super.initState();
    _observerController = ListObserverController(controller: _scrollController)
      ..cacheJumpIndexOffset = false;
    _autoScroll = AutoScrollController(
      scrollController: _scrollController,
      isEnabled: () =>
          ref.read(sidebarSettingsControllerProvider).autoScrollToBottom,
    );
    _beginWindowRamp();
    _scrollController.addListener(_onUserScrollResetNavAnchor);
    registerChatNavigationHandler(_handleNavigation);
    // Initial entry pins to the bottom (latest message), like the web's mount.
    _autoScroll.pinToBottom();
  }

  @override
  void didUpdateWidget(covariant ChatMessageListView oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Keyboard show/hide (or the composer growing) changes the bottom reserve;
    // pan the content by the same delta so what was visible above the composer
    // stays visible — WeChat-style whole-content shift.
    final reserveDelta = widget.bottomReserve - oldWidget.bottomReserve;
    if (reserveDelta.abs() > 0.5) {
      _scrollController.pendingAdjust += reserveDelta;
    }
    _onRowsChanged(oldWidget.rows);
  }

  /// 消息行变了之后，决定留在原处还是回到底部。
  ///
  /// - 末尾追加（发送）、切换话题 → 回到底部；
  /// - 切换分支 → 分叉的那一行在屏幕上就停在原处（多半是刚点了它的切换
  ///   按钮），不在屏幕上则回到新分支的底部；
  /// - 只删不加 → 停在原处。
  void _onRowsChanged(List<List<String>> oldRows) {
    final rows = widget.rows;
    var same = 0;
    while (same < oldRows.length &&
        same < rows.length &&
        listEquals(oldRows[same], rows[same])) {
      same++;
    }
    if (same == oldRows.length && same == rows.length) return;
    _navAnchorIndex = null;
    if (same == oldRows.length) {
      _autoScroll.pinToBottom();
      return;
    }

    final oldIds = {for (final row in oldRows) ...row};
    final ids = {for (final row in rows) ...row};
    final topicSwitched = same == 0 && !ids.any(oldIds.contains);
    if (topicSwitched) _perfScroll.end(cancelled: true);
    if (topicSwitched) _rowCache.clear();

    if (ids.every(oldIds.contains)) {
      // 藏起来的历史里也可能删掉几行，窗口起点要跟着前移。
      final hidden = _hiddenRowCount.clamp(0, oldRows.length);
      _hiddenRowCount =
          hidden -
          oldRows.take(hidden).where((row) => !row.any(ids.contains)).length;
      _rampTargetHidden = _rampTargetHidden.clamp(0, _hiddenRowCount);
      if (_hiddenRowCount < rows.length) return;
    } else if (!topicSwitched &&
        same >= _hiddenRowCount &&
        isHistoryRowOnScreen(
          context,
          same - _hiddenRowCount + _headerCount + _loaderCount,
        )) {
      _autoScroll.unstick();
      return;
    }
    _beginWindowRamp();
    _autoScroll.pinToBottom();
  }

  /// 前 [hidden] 行还没显示时，这一帧再往前显示几行，返回之后还剩多少没显示。
  /// 至少一行；多出来的留给下一帧。只按行数限制不够：几条长消息就能让打开话题
  /// 的那一帧用掉 50 毫秒，而且大半在屏幕外。
  int _hiddenAfterFrame(int hidden) {
    final state = ref.read(chatControllerProvider);
    var next = hidden;
    var cost = 0;
    while (next > _rampTargetHidden && hidden - next < _kRowsPerFrame) {
      cost += DeferredBubble.mountCost(state, widget.rows[next - 1]);
      if (next < hidden && cost > DeferredContentScheduler.frameBudget) break;
      next--;
    }
    return next;
  }

  /// Shows what fits in the first frame of a topic entry and schedules the
  /// frame-by-frame ramp up to [_kInitialWindowRows] — pure post-frame
  /// callbacks, no timers, so older rows stream in with no artificial delay.
  void _beginWindowRamp() {
    _historyAnchor = null;
    final total = widget.rows.length;
    _rampTargetHidden = (total - _kInitialWindowRows).clamp(0, total);
    _hiddenRowCount = _hiddenAfterFrame(total);
    if (_hiddenRowCount <= _rampTargetHidden) {
      _hiddenRowCount = _rampTargetHidden;
      _ramping = false;
      return;
    }
    if (!_ramping) {
      _ramping = true;
      WidgetsBinding.instance.addPostFrameCallback(_rampStep);
    }
  }

  /// During entry the bottom pin follows the growing window.
  void _rampStep(Duration _) {
    if (!mounted || !_ramping) return;
    if (_hiddenRowCount <= _rampTargetHidden) {
      _ramping = false;
      return;
    }
    // 骨架气泡正在落地的帧不再加行，两份构建开销不叠在一帧里。
    if (DeferredContentScheduler.instance.isBusy) {
      WidgetsBinding.instance.scheduleFrame();
    } else {
      setState(() {
        _hiddenRowCount = _hiddenAfterFrame(_effectiveHiddenRows);
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        _ramping = false;
        return;
      }
      _rampStep(Duration.zero);
    });
  }

  /// 记录翻页前的第一条消息，避免把新插入的历史行当成原来的阅读位置。
  void _maybeRevealMore(ScrollMetrics metrics) {
    if (_revealScheduled || _ramping || _navCacheBoost) return;
    final hidden = _effectiveHiddenRows;
    if (hidden == 0 ||
        hidden >= widget.rows.length ||
        metrics.extentBefore > _kRevealThreshold) {
      return;
    }
    _revealScheduled = true;
    final anchor = ValueKey(widget.rows[hidden].first);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _ramping ||
          _navCacheBoost ||
          _effectiveHiddenRows != hidden ||
          hidden >= widget.rows.length ||
          widget.rows[hidden].first != anchor.value ||
          _scrollController.positions.length != 1 ||
          _scrollController.position.extentBefore > _kRevealThreshold) {
        _revealScheduled = false;
        return;
      }
      setState(() {
        _historyAnchor = anchor;
        _hiddenRowCount = (hidden - _kRowsPerFrame).clamp(0, hidden);
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _historyAnchor = null;
        _revealScheduled = false;
        // 空行或快速滑到顶部时可能没有下一次滚动通知。
        if (mounted && _scrollController.positions.length == 1) {
          _maybeRevealMore(_scrollController.position);
        }
      });
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// 显式跳转由导航控制器定位，无需测量沿途的历史消息。
  Future<void> _revealDownTo(int targetRow) async {
    if (targetRow >= _effectiveHiddenRows) return;
    _ramping = false;
    setState(() {
      _hiddenRowCount = targetRow.clamp(0, widget.rows.length);
    });
    await WidgetsBinding.instance.endOfFrame;
  }

  /// A user scroll invalidates the chained jump anchor — the next 上一条/
  /// 下一条 re-observes the viewport instead (kelivo resets its anchor the
  /// same way).
  void _onUserScrollResetNavAnchor() {
    if (_navAnchorIndex == null || !_scrollController.hasClients) return;
    if (_scrollController.position.userScrollDirection !=
        ScrollDirection.idle) {
      _navAnchorIndex = null;
    }
  }

  @override
  void dispose() {
    unregisterChatNavigationHandler(_handleNavigation);
    _scrollController.removeListener(_onUserScrollResetNavAnchor);
    _autoScroll.dispose();
    _scrollController.dispose();
    resetHostScrolling(tracker: _perfScroll);
    super.dispose();
  }

  /// Executes a 对话导航 action (invoked directly by [ChatNavigationOverlay]
  /// through the handler registry). 上一条/下一条 step from the chained
  /// [_navAnchorIndex] when present, otherwise from the first row currently
  /// visible (observed via [ListObserverController]), falling back to
  /// 回顶/回底 at the ends — mirroring the web `ChatNavigation`.
  Future<void> _handleNavigation(ChatNavigationAction action) async {
    if (!_navCacheBoost && mounted) {
      setState(() => _navCacheBoost = true);
      // Let the boosted cache build before measuring/jumping.
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
    }
    try {
      await _runNavigation(action);
    } finally {
      if (mounted && _navCacheBoost) {
        setState(() => _navCacheBoost = false);
      }
    }
  }

  /// 距离自适应滑行时长（千问 FlyOutSmoothScroller 的思路）：时长随剩余距离
  /// 占视口的比例缩放并 clamp 在 80–350ms —— 目标就在附近时近似瞬时到位，
  /// 长滑保持现有速度感。
  static Duration _glideDuration(double distancePx, double viewportPx) {
    if (viewportPx <= 0) return const Duration(milliseconds: 300);
    final ms = (distancePx.abs() / viewportPx * 350).clamp(80.0, 350.0);
    return Duration(milliseconds: ms.round());
  }

  Future<void> _runNavigation(ChatNavigationAction action) async {
    switch (action) {
      case ChatNavigationAction.top:
        _navAnchorIndex = null;
        _autoScroll.unstick();
        if (!_scrollController.hasClients) return;
        // Long-distance smooth scrolls would lazily build every message on
        // the way (the web keeps the whole DOM alive, Flutter doesn't), which
        // is what dropped frames. Teleport close to the target first, then
        // finish with a short glide. The glide distance must stay *within*
        // the scrollCacheExtent (1 viewport): everything the glide passes is
        // then already built by the teleport frame, so the animation itself
        // runs completely build-free.
        final topPosition = _scrollController.position;
        final topFar = topPosition.viewportDimension * 0.8;
        if (_effectiveHiddenRows > 0) {
          // Reveal the whole history and land near the top *in the same
          // frame*: the relayout then only builds the top screen, never the
          // hidden rows in between.
          _ramping = false;
          setState(() => _hiddenRowCount = 0);
          _scrollController.jumpTo(topFar);
          await WidgetsBinding.instance.endOfFrame;
          if (!mounted || !_scrollController.hasClients) return;
        } else if (topPosition.pixels > topFar) {
          _scrollController.jumpTo(topFar);
          // Let the teleport frame's build storm (target screen + cache)
          // finish before starting the glide, so the animation's first
          // frames aren't the ones paying for it.
          await WidgetsBinding.instance.endOfFrame;
          if (!mounted || !_scrollController.hasClients) return;
        }
        await _scrollController.animateTo(
          0,
          duration: _glideDuration(
            _scrollController.position.pixels,
            _scrollController.position.viewportDimension,
          ),
          curve: Curves.easeOutCubic,
        );
      case ChatNavigationAction.bottom:
        _navAnchorIndex = null;
        if (_scrollController.hasClients) {
          // Same near-jump + cache-covered short glide as 回顶.
          final position = _scrollController.position;
          final far = position.viewportDimension * 0.8;
          if (position.maxScrollExtent - position.pixels > far) {
            _scrollController.jumpTo(position.maxScrollExtent - far);
            await WidgetsBinding.instance.endOfFrame;
            if (!mounted) return;
          }
          if (!_scrollController.hasClients) return;
          await _scrollController.animateTo(
            _scrollController.position.maxScrollExtent,
            duration: _glideDuration(
              _scrollController.position.maxScrollExtent -
                  _scrollController.position.pixels,
              _scrollController.position.viewportDimension,
            ),
            curve: Curves.easeOutCubic,
          );
        }
        // Re-stick and settle any residual gap (estimated extents can shift
        // while the destination screen builds).
        _autoScroll.pinToBottom();
      case ChatNavigationAction.prevMessage:
      case ChatNavigationAction.nextMessage:
        // The anchor lives in full-row space ([widget.rows] index) so it
        // survives history reveals shifting the list indices.
        var anchorRow = _navAnchorIndex;
        if (anchorRow == null) {
          // isForce: without it the observer skips re-dispatch when the scroll
          // offset hasn't changed since the last observation (e.g. resting at
          // the bottom after the entry pin), returning a null result.
          final result = await _observerController.dispatchOnceObserve(
            isForce: true,
            isDependObserveCallback: false,
          );
          final first = result.observeResult?.firstChild?.index;
          if (first == null || !mounted) return;
          anchorRow =
              first - _headerCount - _loaderCount + _effectiveHiddenRows;
        }
        final delta = action == ChatNavigationAction.prevMessage ? -1 : 1;
        final targetRow = anchorRow + delta;
        if (targetRow < 0) {
          return _handleNavigation(ChatNavigationAction.top);
        }
        if (targetRow >= widget.rows.length) {
          return _handleNavigation(ChatNavigationAction.bottom);
        }
        if (targetRow < _effectiveHiddenRows) {
          // Stepping into hidden history: reveal a page above it first.
          await _revealDownTo(
            (targetRow - _kNavigationPageRows + 1).clamp(0, targetRow),
          );
          if (!mounted) return;
        }
        _navAnchorIndex = targetRow;
        _autoScroll.unstick();
        // Smooth scroll like the web's `scrollIntoView({behavior: 'smooth'})`.
        // The enlarged scrollCacheExtent keeps the neighbouring bubbles built
        // ahead of time, so the animation runs without mid-flight builds.
        // 上/下一条只跨一行，短时长快速到位（FlyOutSmoothScroller 的
        // 短距离快档），消除拖拽感。
        await _observerController.animateTo(
          index: targetRow - _effectiveHiddenRows + _headerCount + _loaderCount,
          alignment: 0,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
        );
        if (mounted && targetRow < widget.rows.length) {
          ref
              .read(navHighlightMessageIdProvider.notifier)
              .flash(widget.rows[targetRow].first);
        }
    }
  }

  /// Handles a mini-map scroll-to-message request, revealing hidden history
  /// first when the target is above the current window.
  Future<void> _scrollToMessageFromMiniMap(String messageId) async {
    final rowIndex = widget.rows.indexWhere((row) => row.contains(messageId));
    if (rowIndex < 0) return;
    if (rowIndex < _effectiveHiddenRows) {
      await _revealDownTo(rowIndex);
      if (!mounted) return;
    }
    _navAnchorIndex = rowIndex;
    _autoScroll.unstick();
    ref.read(navHighlightMessageIdProvider.notifier).flash(messageId);
    final hidden = _effectiveHiddenRows;
    var listIndex = rowIndex - hidden + _headerCount + _loaderCount;
    if (widget.isSelecting) {
      // Multi-select expands 对比 groups into one list item per message.
      for (final row in widget.rows.getRange(hidden, rowIndex)) {
        listIndex += row.length - 1;
      }
      listIndex += widget.rows[rowIndex].indexOf(messageId);
    }
    await _observerController.animateTo(
      index: listIndex,
      alignment: 0.1,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    PerfMonitor.instance.mark(PerfMarker.messagesBuild);
    final isSelecting = widget.isSelecting;
    // Kelivo-style history window: only the most recent rows are rendered on
    // entry; older history is revealed page-by-page near the top. Multi-select
    // keeps the same window — revealing everything at once would remap every
    // row's index and drop the reading position.
    final hiddenRows = _effectiveHiddenRows;
    final windowRows = hiddenRows > 0
        ? widget.rows.sublist(hiddenRows)
        : widget.rows;
    // Multi-select shows every message individually so each can be ticked; the
    // 对比 grouping only applies to the normal (read) view.
    final rows = isSelecting
        ? <List<String>>[
            for (final row in windowRows)
              for (final id in row) <String>[id],
          ]
        : windowRows;
    final headerCount = _headerCount;
    final loaderCount = _loaderCount;
    // Stable row-key → index map for `findChildIndexCallback`: when a history
    // reveal prepends rows, the sliver re-maps the existing elements to their
    // shifted indices instead of rebuilding every visible row as a different
    // message (which flashed skeletons and lost the scroll anchor).
    final rowIndexByKey = <String, int>{
      for (var i = 0; i < rows.length; i++) rows[i].first: i,
    };
    final selectedIds = isSelecting
        ? ref.watch(messageSelectionProvider.select((s) => s.selectedIds))
        : const <String>{};

    // Listen for scroll-to-message requests from the mini map.
    ref.listen<String?>(scrollToMessageIdProvider, (prev, messageId) {
      if (messageId == null) return;
      ref.read(scrollToMessageIdProvider.notifier).clear();
      _scrollToMessageFromMiniMap(messageId);
    });

    // 消息分割线 (设置 tab 常规设置)：开启时在相邻消息之间画一条分割线。
    final showDivider = ref.watch(
      sidebarSettingsControllerProvider.select((s) => s.showMessageDivider),
    );
    final isPlain = ref.watch(
      sidebarSettingsControllerProvider.select(
        (s) => s.messageStyle == MessageStyle.plain,
      ),
    );
    // Report the visible message count and live scroll state to the performance
    // monitor, so scroll jank can be attributed to "/chat scrolling". Both are
    // no-ops while the monitor is stopped.
    PerfMonitor.instance.setMessages(
      widget.rows.length,
      route: AppRouter.chatPath,
    );
    // 消息可选中复制: a tap anywhere in the list clears a lingering text
    // selection held by a message's [MessageSelectionArea] (each message wraps
    // its own small SelectionArea, so a tap on another bubble / blank space
    // never reaches the area holding the selection).
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (event) =>
          MessageSelectionArea.clearOutside(event.position),
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) {
          reportHostScrolling(
            n,
            tracker: _perfScroll,
            route: AppRouter.chatPath,
            action: PerfAction.messageScroll,
          );
          if (n is ScrollUpdateNotification && n.depth == 0) {
            _maybeRevealMore(n.metrics);
          }
          return false;
        },
        child: ListViewObserver(
          controller: _observerController,
          child: HistoryList(
            historyAnchor: _historyAnchor,
            controller: _scrollController,
            // 千问式拦截：禁用焦点 / showOnScreen 驱动的隐式滚动，气泡内
            // 文本选择、可聚焦控件获焦都不再拉动列表。
            physics: const NoImplicitScrollPhysics(),
            // QQ getExtraLayoutSpace pattern: enlarged only while a navigation
            // jump is in flight (so the glide path is pre-built); the framework
            // default otherwise, keeping off-viewport layout and memory small.
            scrollCacheExtent: _navCacheBoost
                ? const ScrollCacheExtent.viewport(1)
                : null,
            padding: EdgeInsets.fromLTRB(0, 8, 0, 8 + widget.bottomReserve),
            itemCount: rows.length + headerCount + loaderCount,
            findChildIndexCallback: (key) {
              if (key is! ValueKey<String>) return null;
              final rowIndex = rowIndexByKey[key.value];
              if (rowIndex == null) return null;
              return rowIndex + headerCount + loaderCount;
            },
            itemBuilder: (context, index) {
              // A slim spinner tops the list while older history is hidden — it
              // loads in as the user scrolls up (WeChat-style), never eagerly.
              if (loaderCount == 1 && index == 0) {
                return const _HistoryLoadingRow();
              }
              // The system-prompt bubble is the first item when enabled; it scrolls
              // with the list and is never part of multi-select.
              if (headerCount == 1 && index == 0) {
                return const SystemPromptBubble();
              }
              final rowIndex = index - headerCount - loaderCount;
              final row = rows[rowIndex];
              // Plain style uses its own bottom border; bubble style uses a Divider
              // when the setting is on.
              final needsDivider =
                  isPlain || (showDivider && rowIndex < rows.length - 1);
              final signature = (
                row.join(','),
                isPlain,
                isSelecting,
                selectedIds.contains(row.first),
                needsDivider ? Theme.of(context).brightness : null,
              );
              final cached = _rowCache[row.first];
              if (cached != null && cached.$1 == signature) return cached.$2;

              // A multi-member row is a multi-model 对比 group; a single-member row is
              // an ordinary message.
              Widget item;
              if (row.length > 1) {
                item = MultiModelMessageGroup(
                  key: ValueKey('group:${row.join(',')}'),
                  memberIds: row,
                );
              } else {
                final id = row.first;
                // Stable per-message key so Flutter's element diff reuses the
                // existing bubble across appends/reorders.
                final Widget bubble = isPlain
                    ? PlainStyleMessage(key: ValueKey(id), messageId: id)
                    : ChatMessageBubble(key: ValueKey(id), messageId: id);
                // Wrap with selection checkbox when in multi-select mode.
                item = isSelecting
                    ? SelectableMessageRow(
                        messageId: id,
                        selected: selectedIds.contains(id),
                        child: bubble,
                      )
                    : bubble;
              }

              // Heavy terminal bubbles first mount as a skeleton and materialize
              // over the following frames — the frame that runs the page
              // transition never pays for a giant bubble's build.
              if (!isSelecting) {
                item = DeferredBubble(rowIds: row, child: item);
              }

              // Navigation landing flash (web scrollToMessage's 1.6s highlight).
              item = NavFlashHighlight(messageId: row.first, child: item);

              if (needsDivider) {
                final dividerColor =
                    Theme.of(context).brightness == Brightness.dark
                    ? const Color(0x1AFFFFFF)
                    : const Color(0x14000000);
                item = Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    item,
                    Divider(height: 1, thickness: 1, color: dividerColor),
                  ],
                );
              }
              // The stable per-row key on the sliver's direct child is what
              // `findChildIndexCallback` resolves, keeping elements (and their
              // keep-alive / deferred state) across history reveals.
              final built = KeepAliveItem(
                key: ValueKey<String>(row.first),
                child: item,
              );
              _rowCache[row.first] = (signature, built);
              return built;
            },
          ),
        ),
      ),
    );
  }
}

/// The slim spinner row shown above the rendered window while older history
/// is still hidden (revealed page-by-page as the user scrolls up).
class _HistoryLoadingRow extends StatelessWidget {
  const _HistoryLoadingRow();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Center(
        child: SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: Theme.of(
              context,
            ).colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
          ),
        ),
      ),
    );
  }
}
