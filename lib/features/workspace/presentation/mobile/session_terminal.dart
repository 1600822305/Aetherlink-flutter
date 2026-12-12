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
class SessionTerminalAttachment {
  SessionTerminalAttachment(
    this.session, {
    this.previewExecutionId,
    this.canWrite,
    bool active = true,
    String Function(String)? transform,
  }) {
    final preview = previewExecutionId;
    final String history;
    if (preview == null) {
      history = session.snapshot();
      terminal.onOutput = (data) {
        if (_canWrite) {
          session.writeUserInput(transform == null ? data : transform(data));
        }
      };
      terminal.onResize = (width, height, _, __) {
        _hasSize = true;
        if (_active) session.resizeFor(this, width, height);
      };
      setActive(active);
    } else {
      history = session.executionId == preview
          ? session.outputSince(session.executionStartOffset).output
          : '';
    }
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
    _sub = session.viewChunks.listen(_onChunk);
    // 历史可达数百 KB，构造常发生在 build 里：推迟到事件循环下一轮再
    // 回放，期间到达的实时输出先暂存，保证与历史的先后顺序。
    ready = Future<void>(() {
      final pending = _pending;
      _pending = null;
      if (pending == null) return;
      // 缓冲里就是 PTY 原始字节（含 \r\n 与 ANSI 序列），直接回放。
      // 历史按当时的窗口宽度排版，换了屏宽可能错位：先给一行分隔提示。
      if (preview == null && history.isNotEmpty) {
        terminal.write('\x1b[2m── 历史输出（按当时窗口宽度排版）──\x1b[0m\r\n');
      }
      terminal.write(history);
      pending.forEach(_writeLive);
    });
  }

  final PooledWorkspaceSession session;
  final String? previewExecutionId;
  final bool Function()? canWrite;
  final Terminal terminal = Terminal(maxLines: 10000);
  final TerminalController controller = TerminalController();
  final FocusNode focusNode = FocusNode();
  StreamSubscription<SessionViewChunk>? _sub;
  List<SessionViewChunk>? _pending = [];
  bool _replyEnabled = false;
  bool _hasSize = false;
  bool _active = false;
  bool _detached = false;
  int _activation = 0;

  bool get _canWrite =>
      _active &&
      session.alive &&
      session.isActiveViewer(this) &&
      (canWrite?.call() ?? true);

  void setActive(bool active) {
    if (_detached || previewExecutionId != null || active == _active) return;
    _active = active;
    _activation++;
    if (active) {
      session.addViewer(this);
      session.activateViewer(this);
      if (_hasSize) {
        session.resizeFor(this, terminal.viewWidth, terminal.viewHeight);
      }
    } else {
      session.removeViewer(this);
      focusNode.unfocus();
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

  /// 历史回放完成（detach 早于回放时直接完成、不再回放）。
  late final Future<void> ready;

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
    // 广播异步到达，期间主视图可能已经切换，同一查询只交给当时的应答者。
    _replyEnabled =
        identical(chunk.responder, this) &&
        chunk.executionId == session.executionId;
    try {
      terminal.write(chunk.data);
    } finally {
      _replyEnabled = false;
    }
  }

  Future<void> detach() async {
    if (_detached) return;
    setActive(false);
    _detached = true;
    _pending = null;
    terminal.onOutput = null;
    terminal.onReply = null;
    terminal.onClipboardStore = null;
    terminal.onResize = null;
    final sub = _sub;
    _sub = null;
    // 当前帧的 TerminalView 可能仍持有 focusNode / controller，帧末再释放。
    SchedulerBinding.instance.addPostFrameCallback((_) {
      focusNode.dispose();
      controller.dispose();
      terminal.dispose();
    });
    SchedulerBinding.instance.ensureVisualUpdate();
    await sub?.cancel();
  }
}

/// AI 会话围观视图顶部的状态条：实时显示会话是否被 AI 命令占用，
/// 让用户知道此刻键入会不会打进 AI 正在跑的命令；忙时提供一键中断。
class AiSessionStatusBar extends StatelessWidget {
  const AiSessionStatusBar({required this.view, super.key});

  final SessionTerminalAttachment view;
  PooledWorkspaceSession get session => view.session;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        session.busyListenable,
        session.recovery,
        session.userInput,
      ]),
      builder: (context, _) =>
          _status(context, session.busy, session.recovery.value),
    );
  }

  Widget _status(BuildContext context, bool busy, SessionRecovery recovery) {
    final executionId = session.executionId;
    return Container(
      height: 30,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      color: busy ? const Color(0xFF3A2E12) : const Color(0xFF16281B),
      child: Row(
        children: [
          Icon(
            busy ? LucideIcons.loader : LucideIcons.check,
            size: 13,
            color: busy ? Colors.amberAccent : Colors.greenAccent,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              switch (recovery) {
                SessionRecovery.confirming => '已请求中断 · 正在确认终端状态',
                SessionRecovery.unknown => '终端状态未知 · 请查看输出或关闭并重建会话',
                SessionRecovery.none =>
                  busy
                      ? 'AI 命令执行中 · 可直接回答'
                      : session.hasUserInput
                      ? '手动输入中 · AI 暂停写入'
                      : '终端空闲 · 你和 AI 均可使用',
              },
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                color: busy ? Colors.amberAccent : Colors.white60,
              ),
            ),
          ),
          if (!busy && session.hasUserInput)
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
          if (busy && executionId != null && recovery == SessionRecovery.none)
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
