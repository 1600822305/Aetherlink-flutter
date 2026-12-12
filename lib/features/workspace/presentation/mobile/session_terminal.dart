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
  Terminal terminal,
) async {
  final data = await Clipboard.getData(Clipboard.kTextPlain);
  final text = data?.text;
  if (text == null || text.isEmpty) {
    if (context.mounted) AppToast.info(context, '剪贴板为空');
    return;
  }
  terminal.paste(text);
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

/// 会话池会话的联动视图状态：接入会话回放历史缓冲 + 订阅实时输出，
/// 键入直接写进会话 stdin（用户可接管）。detach 只断订阅，不关会话
/// 本身（会话生命周期归会话池 / AI 管）。
class SessionTerminalAttachment {
  SessionTerminalAttachment(
    this.session, {
    String Function(String)? transform,
  }) {
    final history = session.snapshot();
    session.addViewer(this);
    // 终端图标字体按需下载注册（已加载 / 下载中时无开销）。
    unawaited(TerminalIconFont.instance.ensureLoaded());
    _sub = session.chunks.listen(_onChunk);
    terminal.onOutput = (data) {
      if (session.alive) {
        session.writeUserInput(transform == null ? data : transform(data));
      }
    };
    // 多视图同时接入同一会话时取最小尺寸（见 resizeFor），不互相抢尺寸。
    terminal.onResize = (width, height, _, __) =>
        session.resizeFor(this, width, height);
    // 历史可达数百 KB，构造常发生在 build 里：推迟到事件循环下一轮再
    // 回放，期间到达的实时输出先暂存，保证与历史的先后顺序。
    ready = Future<void>(() {
      final pending = _pending;
      _pending = null;
      if (pending == null) return;
      // 缓冲里就是 PTY 原始字节（含 \r\n 与 ANSI 序列），直接回放。
      // 历史按当时的窗口宽度排版，换了屏宽可能错位：先给一行分隔提示。
      if (history.isNotEmpty) {
        terminal.write('\x1b[2m── 历史输出（按当时窗口宽度排版）──\x1b[0m\r\n');
      }
      terminal.write(history);
      pending.forEach(terminal.write);
    });
  }

  final PooledWorkspaceSession session;
  final Terminal terminal = Terminal(maxLines: 10000);
  final TerminalController controller = TerminalController();
  final FocusNode focusNode = FocusNode();
  StreamSubscription<String>? _sub;
  List<String>? _pending = [];

  /// 历史回放完成（detach 早于回放时直接完成、不再回放）。
  late final Future<void> ready;

  void _onChunk(String data) {
    final pending = _pending;
    if (pending != null) {
      pending.add(data);
    } else {
      terminal.write(data);
    }
  }

  bool _detached = false;

  Future<void> detach() async {
    if (!_detached) {
      _detached = true;
      session.removeViewer(this);
    }
    _pending = null;
    terminal.onOutput = null;
    terminal.onResize = null;
    final sub = _sub;
    _sub = null;
    // 当前帧的 TerminalView 可能仍持有 focusNode / controller，帧末再释放。
    SchedulerBinding.instance.addPostFrameCallback((_) {
      focusNode.dispose();
      controller.dispose();
    });
    SchedulerBinding.instance.ensureVisualUpdate();
    await sub?.cancel();
  }
}

/// AI 会话围观视图顶部的状态条：实时显示会话是否被 AI 命令占用，
/// 让用户知道此刻键入会不会打进 AI 正在跑的命令；忙时提供一键中断。
class AiSessionStatusBar extends StatelessWidget {
  const AiSessionStatusBar({required this.session, super.key});

  final PooledWorkspaceSession session;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([session.busyListenable, session.recovery]),
      builder: (context, _) =>
          _status(context, session.busy, session.recovery.value),
    );
  }

  Widget _status(BuildContext context, bool busy, SessionRecovery recovery) {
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
                  busy ? 'AI 命令执行中 · 此刻键入会打进该命令的 stdin' : '会话空闲 · 可直接键入接管',
              },
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                color: busy ? Colors.amberAccent : Colors.white60,
              ),
            ),
          ),
          if (busy && recovery == SessionRecovery.none)
            GestureDetector(
              onTap: () {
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
              'AI · ${session.name}',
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
    if (!context.mounted) return;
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
        // 空闲直接关；有命令在跑时关会终止它，再确认一次。
        if (session.busy) {
          await _confirmClose(context);
        } else {
          onClose!();
        }
    }
  }

  /// PTY 原始缓冲 → 纯文本：去 ANSI/OSC 控制序列，统一换行。
  static String _plainText(String raw) => raw
      .replaceAll(RegExp(r'\x1B\][^\x07\x1B]*(\x07|\x1B\\)'), '')
      .replaceAll(RegExp(r'\x1B\[[0-?]*[ -/]*[@-~]'), '')
      .replaceAll(RegExp(r'\x1B[@-Z\\-_]'), '')
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '');

  Future<void> _confirmClose(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('关闭会话'),
        content: Text('会话「${session.name}」正有命令在跑，关闭会终止它并释放池位。确定关闭？'),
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
    if (confirmed == true) onClose!();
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
