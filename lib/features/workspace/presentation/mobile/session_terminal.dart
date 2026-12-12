// 会话池终端的共享 UI 层：工作区终端页与智能体工作台「终端」tab 共用
// 同一套「PooledWorkspaceSession ↔ xterm」联动逻辑与小组件，两处只做
// 布局壳的差异适配，功能（围观/接管/状态条/会话 chip/关闭）保持一致。

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:xterm3/xterm.dart';

import 'package:aetherlink_flutter/features/workspace/application/workspace_session_pool.dart';
import 'package:aetherlink_flutter/shared/widgets/app_toast.dart';
import 'package:aetherlink_flutter/shared/widgets/page_swipe_lock.dart';
import 'package:aetherlink_flutter/features/workspace/application/terminal_icon_font.dart';

/// 复制当前选区（长按拖拽选中后点复制键）。
Future<void> copyTerminalSelection(
  BuildContext context,
  Terminal terminal,
  TerminalController controller,
) async {
  final range = controller.selection;
  if (range == null) {
    AppToast.info(context, '先长按选中要复制的内容');
    return;
  }
  final text = terminal.buffer.getText(range);
  controller.clearSelection();
  await Clipboard.setData(ClipboardData(text: text));
  if (context.mounted) AppToast.info(context, '已复制');
}

/// 粘贴剪贴板（走 bracketed paste，多行命令不会被逐行执行）。
Future<void> pasteClipboardToTerminal(
  BuildContext context,
  Terminal terminal, {
  required bool Function() canPaste,
  required TerminalController controller,
}) async {
  if (!canPaste()) return;
  final data = await Clipboard.getData(Clipboard.kTextPlain);
  if (!context.mounted || !canPaste()) return;
  final text = data?.text;
  if (text == null || text.isEmpty) {
    AppToast.info(context, '剪贴板为空');
    return;
  }
  terminal.paste(text);
  controller.clearSelection();
}

/// 终端拖选期间临时锁住所在翻页容器的横滑（[PageSwipeLock]）。
///
/// 只跟手指走、不存状态：有手指按着且（按下时已有选区 / 按着期间选区
/// 变化）就持有锁，最后一根手指抬起或取消即释放；销毁时必释放。
/// 选区之后留着不影响翻页。按下时已有选区也锁，是为了拖选区手柄时
/// 不被翻页抢走（手柄画在 Overlay 里，所以用全局指针路由监听手指）。
class TerminalSelectionPageLock extends StatefulWidget {
  const TerminalSelectionPageLock({
    super.key,
    required this.controller,
    required this.child,
  });

  final TerminalController? controller;
  final Widget child;

  @override
  State<TerminalSelectionPageLock> createState() =>
      _TerminalSelectionPageLockState();
}

class _TerminalSelectionPageLockState extends State<TerminalSelectionPageLock> {
  final Set<int> _pointers = {};
  PageSwipeLock? _lock;
  bool _holding = false;

  @override
  void initState() {
    super.initState();
    widget.controller?.addListener(_onSelection);
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final lock = PageSwipeLock.maybeOf(context);
    if (identical(lock, _lock)) return;
    if (_holding) _lock?.release(this);
    _lock = lock;
    if (_holding) _lock?.acquire(this);
  }

  @override
  void didUpdateWidget(covariant TerminalSelectionPageLock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?.removeListener(_onSelection);
      widget.controller?.addListener(_onSelection);
      _setHolding(false);
    }
  }

  @override
  void dispose() {
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    widget.controller?.removeListener(_onSelection);
    _lock?.release(this);
    super.dispose();
  }

  bool get _hasSelection => widget.controller?.selection != null;

  void _onPointer(PointerEvent event) {
    if (event is PointerDownEvent) {
      _pointers.add(event.pointer);
      if (_hasSelection) _setHolding(true);
    } else if (event is PointerUpEvent || event is PointerCancelEvent) {
      _pointers.remove(event.pointer);
      if (_pointers.isEmpty) _setHolding(false);
    }
  }

  void _onSelection() {
    if (_pointers.isEmpty) return;
    _setHolding(_hasSelection);
  }

  void _setHolding(bool value) {
    if (value == _holding) return;
    _holding = value;
    value ? _lock?.acquire(this) : _lock?.release(this);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// 预览仅订阅指定执行的输出，主视图在激活时取得 PTY 的输入和尺寸权限。
/// 隐藏的主视图暂停订阅以停止解析输出，重新激活时按游标补齐增量并保留滚动位置。
class SessionTerminalAttachment {
  SessionTerminalAttachment(
    this.session, {
    this.previewExecutionId,
    this.canWrite,
    bool active = true,
    String Function(String)? transform,
  }) {
    scrollController.addListener(_onScroll);
    // xterm 未设置 onReply 时会回退到 onOutput，协议应答必须独立于用户键入。
    terminal.onReply = (data) {
      if (_replyEnabled && _canWrite) session.writeReply(data);
    };
    // 禁止历史和只读预览中的 OSC 52 覆盖系统剪贴板。
    terminal.onClipboardStore = (_, text) {
      if (_replyEnabled && _canWrite && focusNode.hasFocus) {
        unawaited(Clipboard.setData(ClipboardData(text: text)));
      }
    };
    // 终端图标字体按需下载注册（已加载 / 下载中时无开销）。
    unawaited(TerminalIconFont.instance.ensureLoaded());

    final preview = previewExecutionId;
    if (preview == null) {
      terminal.onOutput = (data) {
        if (_canWrite) {
          session.writeUserInput(transform == null ? data : transform(data));
        }
      };
      terminal.onResize = (width, height, _, __) {
        _hasSize = true;
        if (_active && session.alive) session.resizeFor(this, width, height);
      };
      if (active) {
        setActive(true);
      } else {
        _completeReady();
      }
    } else {
      final history = session.executionId == preview
          ? session.outputSince(session.executionStartOffset).output
          : '';
      _cursor = session.outputCursor;
      _pending = [];
      _sub = session.viewChunks.listen(_onChunk);
      final epoch = ++_replayEpoch;
      Future<void>(() => _flushInitial(epoch, history, withHeader: false));
    }
  }

  final PooledWorkspaceSession session;
  final String? previewExecutionId;
  final bool Function()? canWrite;
  final Terminal terminal = Terminal(maxLines: 10000);
  final TerminalController controller = TerminalController();
  final ScrollController scrollController = ScrollController();
  final FocusNode focusNode = FocusNode();
  final ValueNotifier<bool> followingOutput = ValueNotifier(true);
  final ValueNotifier<bool> activeListenable = ValueNotifier(false);
  StreamSubscription<SessionViewChunk>? _sub;
  List<SessionViewChunk>? _pending;
  final Completer<void> _readyCompleter = Completer<void>();
  bool _replyEnabled = false;
  bool _hasSize = false;
  bool _active = false;
  bool _viewerRegistered = false;
  bool _previewVisible = true;
  bool _detached = false;
  bool _replayed = false;
  int _cursor = 0;
  int _replayEpoch = 0;
  int _activation = 0;

  bool get isActive => _active;
  bool get isSubscribed => _sub != null;

  bool get _canWrite =>
      _active &&
      session.alive &&
      session.isActiveViewer(this) &&
      (canWrite?.call() ?? true);

  /// 历史回放完成（detach 或隐藏早于回放时直接完成、不再回放）。
  Future<void> get ready => _readyCompleter.future;

  void _completeReady() {
    if (!_readyCompleter.isCompleted) _readyCompleter.complete();
  }

  void _onScroll() {
    if (_detached || !scrollController.hasClients) return;
    final pos = scrollController.position;
    final atBottom = (pos.maxScrollExtent - pos.pixels) <= 24;
    if (followingOutput.value != atBottom) {
      followingOutput.value = atBottom;
    }
  }

  void scrollToBottom() {
    if (_detached) return;
    followingOutput.value = true;
    if (!scrollController.hasClients) return;
    final pos = scrollController.position;
    if (pos.pixels != pos.maxScrollExtent) {
      pos.jumpTo(pos.maxScrollExtent);
    }
  }

  void _startInitialReplay() {
    if (_pending != null) return;
    final epoch = ++_replayEpoch;
    final history = session.snapshot();
    _cursor = session.outputCursor;
    _pending = [];
    if (session.alive) {
      _sub = session.viewChunks.listen(_onChunk);
    }
    Future<void>(() => _flushInitial(epoch, history, withHeader: true));
  }

  void _flushInitial(int epoch, String history, {required bool withHeader}) {
    if (_detached || epoch != _replayEpoch) {
      _completeReady();
      return;
    }
    if ((previewExecutionId == null && !_active) ||
        (previewExecutionId != null && !_previewVisible)) {
      _pending = null;
      _completeReady();
      return;
    }
    final pending = _pending;
    _pending = null;
    if (pending == null) {
      _completeReady();
      return;
    }
    _replayed = true;
    // 缓冲里就是 PTY 原始字节（含 \r\n 与 ANSI 序列），直接回放。
    // 历史按当时的窗口宽度排版，换了屏宽可能错位：先给一行分隔提示。
    if (withHeader && history.isNotEmpty) {
      terminal.write('\x1b[2m── 历史输出（按当时窗口宽度排版）──\x1b[0m\r\n');
    }
    if (history.isNotEmpty) {
      terminal.write(history);
    }
    pending.forEach(_writeLive);
    _completeReady();
  }

  /// 补齐暂停期间积累的增量输出（已关闭会话也可安全调用以展示退出前的尾部输出）。
  void catchUp() {
    if (_detached || previewExecutionId != null) return;
    if (!_replayed) {
      final history = session.snapshot();
      _cursor = session.outputCursor;
      _replayed = true;
      if (history.isNotEmpty) {
        terminal.write('\x1b[2m── 历史输出（按当时窗口宽度排版）──\x1b[0m\r\n');
        terminal.write(history);
      }
      return;
    }
    final delta = session.outputSince(_cursor);
    _cursor = delta.cursor;
    if (delta.output.isEmpty) return;
    terminal.write(delta.output);
    if (followingOutput.value) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (!_detached && followingOutput.value) scrollToBottom();
      });
    }
  }

  void setActive(bool active) {
    if (_detached || previewExecutionId != null || active == _active) return;
    _active = active;
    activeListenable.value = active;
    _activation++;
    if (active) {
      if (session.alive && !_viewerRegistered) {
        _viewerRegistered = true;
        session.addViewer(this);
        session.activateViewer(this);
        if (_hasSize) {
          session.resizeFor(this, terminal.viewWidth, terminal.viewHeight);
        }
      }
      if (!_replayed) {
        _startInitialReplay();
      } else {
        catchUp();
        if (session.alive && _sub == null) {
          _sub = session.viewChunks.listen(_onChunk);
        }
      }
    } else {
      _replayEpoch++;
      if (!_replayed) {
        _pending = null;
        _completeReady();
      }
      final sub = _sub;
      _sub = null;
      unawaited(sub?.cancel());
      if (_viewerRegistered) {
        _viewerRegistered = false;
        session.removeViewer(this);
      }
      focusNode.unfocus();
    }
  }

  /// 焦点预览在工作台整体隐藏（如滑回聊天）时暂停订阅，切回可见时按游标补齐本次执行。
  void setPreviewVisible(bool visible) {
    final preview = previewExecutionId;
    if (_detached || preview == null || visible == _previewVisible) return;
    _previewVisible = visible;
    if (!visible) {
      _replayEpoch++;
      if (!_replayed) {
        _pending = null;
        _completeReady();
      }
      final sub = _sub;
      _sub = null;
      unawaited(sub?.cancel());
      return;
    }
    if (session.executionId != preview) return;
    if (!_replayed) {
      final history = session.outputSince(session.executionStartOffset).output;
      _cursor = session.outputCursor;
      _replayed = true;
      if (history.isNotEmpty) {
        terminal.write(history);
      }
    } else {
      final delta = session.outputSince(_cursor);
      _cursor = delta.cursor;
      if (delta.output.isNotEmpty) {
        terminal.write(delta.output);
      }
    }
    if (session.alive && _sub == null) {
      _sub = session.viewChunks.listen(_onChunk);
    }
  }

  Future<void> pasteClipboard(BuildContext context) {
    final activation = _activation;
    final generation = session.executionGeneration;
    final executionId = session.executionId;
    return pasteClipboardToTerminal(
      context,
      terminal,
      controller: controller,
      canPaste: () =>
          _canWrite &&
          activation == _activation &&
          generation == session.executionGeneration &&
          executionId == session.executionId,
    );
  }

  void _onChunk(SessionViewChunk chunk) {
    if (_detached) return;
    if (previewExecutionId != null && previewExecutionId != chunk.executionId) {
      return;
    }
    final pending = _pending;
    if (pending != null) {
      pending.add(chunk);
    } else {
      _writeLive(chunk);
    }
  }

  void _writeLive(SessionViewChunk chunk) {
    if (chunk.endCursor <= _cursor) return;
    final startCursor = chunk.endCursor - chunk.data.length;
    final data = startCursor < _cursor
        ? chunk.data.substring(_cursor - startCursor)
        : chunk.data;
    _cursor = chunk.endCursor;
    // 广播异步到达，期间主视图可能已经切换，同一查询只交给当时的应答者。
    _replyEnabled =
        identical(chunk.responder, this) &&
        chunk.executionId == session.executionId;
    try {
      terminal.write(data);
    } finally {
      _replyEnabled = false;
    }
  }

  Future<void> detach() async {
    if (_detached) return;
    setActive(false);
    _detached = true;
    _replayEpoch++;
    _pending = null;
    _completeReady();
    scrollController.removeListener(_onScroll);
    terminal.onOutput = null;
    terminal.onReply = null;
    terminal.onClipboardStore = null;
    terminal.onResize = null;
    final sub = _sub;
    _sub = null;
    // 当前帧的 TerminalView 可能仍持有 focusNode / controller / scrollController，帧末再释放。
    SchedulerBinding.instance.addPostFrameCallback((_) {
      focusNode.dispose();
      controller.dispose();
      scrollController.dispose();
      followingOutput.dispose();
      activeListenable.dispose();
      terminal.dispose();
    });
    SchedulerBinding.instance.ensureVisualUpdate();
    await sub?.cancel();
  }
}

/// AI 会话围观视图顶部的状态条：实时显示会话是否被 AI 命令占用、耗时、
/// 手动输入保护、已关闭只读提示及跟随输出入口；忙时提供一键中断。
class AiSessionStatusBar extends StatefulWidget {
  const AiSessionStatusBar({
    required this.view,
    this.onDismissClosed,
    super.key,
  });

  final SessionTerminalAttachment view;
  final VoidCallback? onDismissClosed;

  @override
  State<AiSessionStatusBar> createState() => _AiSessionStatusBarState();
}

class _AiSessionStatusBarState extends State<AiSessionStatusBar> {
  Timer? _elapsedTimer;

  PooledWorkspaceSession get _session => widget.view.session;

  @override
  void initState() {
    super.initState();
    _attachListeners(widget.view);
    _syncTimer();
  }

  @override
  void didUpdateWidget(covariant AiSessionStatusBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.view, widget.view)) {
      _detachListeners(oldWidget.view);
      _attachListeners(widget.view);
      _syncTimer();
    }
  }

  @override
  void dispose() {
    _elapsedTimer?.cancel();
    _detachListeners(widget.view);
    super.dispose();
  }

  void _attachListeners(SessionTerminalAttachment view) {
    view.session.busyListenable.addListener(_onStateChanged);
    view.session.recovery.addListener(_onStateChanged);
    view.session.aliveListenable.addListener(_onStateChanged);
    view.activeListenable.addListener(_onStateChanged);
  }

  void _detachListeners(SessionTerminalAttachment view) {
    view.session.busyListenable.removeListener(_onStateChanged);
    view.session.recovery.removeListener(_onStateChanged);
    view.session.aliveListenable.removeListener(_onStateChanged);
    view.activeListenable.removeListener(_onStateChanged);
  }

  void _onStateChanged() {
    _syncTimer();
  }

  void _syncTimer() {
    final shouldTick =
        widget.view.isActive &&
        _session.alive &&
        _session.busy &&
        _session.recovery.value == SessionRecovery.none;
    if (shouldTick) {
      _elapsedTimer ??= Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else {
      _elapsedTimer?.cancel();
      _elapsedTimer = null;
    }
  }

  String _formatElapsed(DateTime? startedAt) {
    if (startedAt == null) return '';
    final elapsed = DateTime.now().difference(startedAt);
    final total = elapsed.isNegative ? 0 : elapsed.inSeconds;
    final mins = (total ~/ 60).toString().padLeft(2, '0');
    final secs = (total % 60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  @override
  Widget build(BuildContext context) {
    final view = widget.view;
    final session = view.session;
    return ListenableBuilder(
      listenable: Listenable.merge([
        session.busyListenable,
        session.recovery,
        session.userInput,
        session.aliveListenable,
        view.followingOutput,
        view.activeListenable,
      ]),
      builder: (context, _) => _status(
        context,
        alive: session.alive,
        busy: session.busy,
        recovery: session.recovery.value,
        following: view.followingOutput.value,
      ),
    );
  }

  Widget _status(
    BuildContext context, {
    required bool alive,
    required bool busy,
    required SessionRecovery recovery,
    required bool following,
  }) {
    final view = widget.view;
    final session = view.session;
    final executionId = session.executionId;
    final elapsed = _formatElapsed(session.executionStartedAt);

    final Color bg;
    final IconData icon;
    final Color iconColor;
    final String label;
    if (!alive) {
      bg = const Color(0xFF23262F);
      icon = LucideIcons.history;
      iconColor = Colors.white54;
      label = '会话已关闭 · 仅可查看历史';
    } else if (busy) {
      bg = const Color(0xFF3A2E12);
      icon = LucideIcons.loader;
      iconColor = Colors.amberAccent;
      label = switch (recovery) {
        SessionRecovery.confirming => '已请求中断 · 正在确认终端状态',
        SessionRecovery.unknown => '终端状态未知 · 请查看输出或关闭并重建会话',
        SessionRecovery.none =>
          elapsed.isEmpty ? 'AI 执行中 · 可直接回答' : 'AI 执行中 · $elapsed · 可直接回答',
      };
    } else {
      bg = const Color(0xFF16281B);
      icon = LucideIcons.check;
      iconColor = Colors.greenAccent;
      label = session.hasUserInput ? '手动输入中 · AI 暂停写入' : '终端空闲 · 你和 AI 均可使用';
    }

    return Container(
      height: 30,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      color: bg,
      child: Row(
        children: [
          Icon(icon, size: 13, color: iconColor),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                color: !alive
                    ? Colors.white60
                    : busy
                    ? Colors.amberAccent
                    : Colors.white60,
              ),
            ),
          ),
          if (!following)
            GestureDetector(
              onTap: view.scrollToBottom,
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 6),
                child: Text(
                  '跟随输出',
                  style: TextStyle(color: Colors.lightBlueAccent, fontSize: 12),
                ),
              ),
            ),
          if (!alive && widget.onDismissClosed != null)
            GestureDetector(
              onTap: widget.onDismissClosed,
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 4),
                child: Text(
                  '关闭视图',
                  style: TextStyle(color: Colors.white70, fontSize: 12),
                ),
              ),
            ),
          if (alive && !busy && session.hasUserInput)
            GestureDetector(
              onTap: () {
                if (!view._canWrite || session.busy) return;
                if (!session.confirmPrompt(session.confirmationId)) {
                  AppToast.info(context, '请先完成输入或按 Ctrl-U 清空输入行，退出交互程序后再确认');
                }
              },
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 4),
                child: Text(
                  '已回到提示符',
                  style: TextStyle(color: Colors.greenAccent, fontSize: 12),
                ),
              ),
            ),
          if (alive &&
              busy &&
              executionId != null &&
              recovery == SessionRecovery.none)
            GestureDetector(
              onTap: () {
                if (!view._canWrite || session.executionId != executionId) {
                  return;
                }
                try {
                  session.interrupt();
                } on WorkspaceSessionException catch (e) {
                  AppToast.info(context, e.message);
                }
              },
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 4),
                child: Text(
                  '中断',
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.redAccent,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 会话池会话的 tab chip：机器人图标（忙碌琥珀色 / 空闲绿色）+ 会话名；
/// 长按弹出菜单：复制全部输出 / 关闭会话（有命令在跑时再确认一次）。
class SessionChip extends StatelessWidget {
  const SessionChip({
    required this.session,
    required this.selected,
    required this.onTap,
    this.onClose,
    super.key,
  });

  final PooledWorkspaceSession session;
  final bool selected;
  final VoidCallback onTap;

  /// 非空时菜单里出现「关闭会话」，选中后回调（调用方负责真正 close）。
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      onLongPressStart: (d) => _showMenu(context, d.globalPosition),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: selected ? Colors.white12 : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: selected ? Colors.white38 : Colors.white12),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ValueListenableBuilder<bool>(
              valueListenable: session.busyListenable,
              builder: (context, busy, _) => Icon(
                LucideIcons.bot,
                size: 13,
                color: busy ? Colors.amberAccent : Colors.greenAccent,
              ),
            ),
            const SizedBox(width: 6),
            Text(
              '${session.purpose == SessionPurpose.background ? "后台" : "终端"} · ${session.name}',
              style: TextStyle(
                fontSize: 13,
                color: selected ? Colors.white : Colors.white60,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showMenu(BuildContext context, Offset at) async {
    HapticFeedback.selectionClick();
    final confirmation = session.confirmationId;
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromLTWH(at.dx, at.dy, 0, 0),
        Offset.zero & overlay.size,
      ),
      items: [
        const PopupMenuItem(
          value: 'output',
          child: _MenuRow(icon: LucideIcons.clipboardCopy, label: '复制全部输出'),
        ),
        if (onClose != null)
          const PopupMenuItem(
            value: 'close',
            child: _MenuRow(icon: LucideIcons.x, label: '关闭会话', danger: true),
          ),
      ],
    );
    if (!context.mounted || !session.alive) return;
    switch (action) {
      case 'output':
        final text = _plainText(session.snapshot());
        if (text.trim().isEmpty) {
          AppToast.info(context, '会话还没有输出');
          return;
        }
        await Clipboard.setData(ClipboardData(text: text));
        if (context.mounted) AppToast.info(context, '已复制全部输出');
      case 'close':
        bool unchanged() {
          final current = context.widget;
          return current is SessionChip &&
              identical(current.session, session) &&
              current.onClose != null &&
              session.alive &&
              session.confirmationId == confirmation;
        }
        if (unchanged() &&
            (session.busy || session.hasUserInput) &&
            !await _confirmClose(context)) {
          return;
        }
        if (!context.mounted) return;
        if (!unchanged()) {
          AppToast.info(context, '会话状态已变化，请重新确认关闭');
          return;
        }
        onClose?.call();
    }
  }

  /// PTY 原始缓冲 → 纯文本：去 ANSI/OSC 控制序列，统一换行。
  static String _plainText(String raw) => raw
      .replaceAll(RegExp(r'\x1B\][^\x07\x1B]*(\x07|\x1B\\)'), '')
      .replaceAll(RegExp(r'\x1B\[[0-?]*[ -/]*[@-~]'), '')
      .replaceAll(RegExp(r'\x1B[@-Z\\-_]'), '')
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '');

  Future<bool> _confirmClose(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('关闭会话'),
        content: Text('终端「${session.name}」仍在使用，关闭会丢失输入并终止其中的程序。确定关闭？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
    return confirmed == true;
  }
}

class _MenuRow extends StatelessWidget {
  const _MenuRow({
    required this.icon,
    required this.label,
    this.danger = false,
  });

  final IconData icon;
  final String label;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final color = danger ? Theme.of(context).colorScheme.error : null;
    return Row(
      children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: 10),
        Text(label, style: TextStyle(color: color)),
      ],
    );
  }
}
