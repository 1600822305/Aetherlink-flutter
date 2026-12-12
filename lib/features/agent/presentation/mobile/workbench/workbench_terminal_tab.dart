import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:xterm3/flutter.dart';
import 'package:xterm3/xterm.dart';

import 'package:aetherlink_flutter/app/di/agent_terminal_access.dart';
import 'package:aetherlink_flutter/features/agent/application/workbench_terminal_controller.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_task.dart';
import 'package:aetherlink_flutter/features/workspace/presentation/mobile/session_terminal.dart';
import 'package:aetherlink_flutter/features/workspace/presentation/mobile/terminal_extra_keys.dart';
import 'package:aetherlink_flutter/shared/widgets/app_toast.dart';

/// 工作台「终端」tab（UI 稿 §4.3）：实时围观任务绑定工作区里的终端会话，
/// 状态（选中会话、跟随目标、可用性与已关闭只读回看）归
/// [WorkbenchTerminalController] 管理，本 Widget 仅持有 xterm 视图与控制器。
class WorkbenchTerminalTab extends ConsumerStatefulWidget {
  const WorkbenchTerminalTab({
    required this.task,
    required this.active,
    super.key,
  });

  final bool active;
  final AgentTask task;

  @override
  ConsumerState<WorkbenchTerminalTab> createState() =>
      _WorkbenchTerminalTabState();
}

class _WorkbenchTerminalTabState extends ConsumerState<WorkbenchTerminalTab>
    with WidgetsBindingObserver {
  final Map<String, SessionTerminalAttachment> _views = {};
  final TerminalExtraKeysController _extraKeys = TerminalExtraKeysController();
  bool _visible = false;
  late bool _appForeground = _isForeground(
    WidgetsBinding.instance.lifecycleState,
  );
  SessionTerminalAttachment? _currentActiveView;
  SessionTerminalAttachment? _currentClosedView;

  static bool _isForeground(AppLifecycleState? state) => switch (state) {
    AppLifecycleState.paused ||
    AppLifecycleState.hidden ||
    AppLifecycleState.detached => false,
    _ => true,
  };

  WorkbenchTerminalController get _controller =>
      ref.read(workbenchTerminalControllerProvider(widget.task.id).notifier);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didUpdateWidget(covariant WorkbenchTerminalTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.task.id != widget.task.id ||
        oldWidget.task.workspaceId != widget.task.workspaceId) {
      _detachAllViews();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final fg = _isForeground(state);
    if (fg == _appForeground) return;
    _appForeground = fg;
    _syncViewActivation();
  }

  void _syncViewActivation() {
    if (!mounted) return;
    _visible =
        widget.active &&
        _appForeground &&
        (ModalRoute.isCurrentOf(context) ?? true);
    if (_visible) {
      _currentClosedView?.catchUp();
    }
    for (final candidate in _views.values) {
      candidate.setActive(
        _visible &&
            identical(candidate, _currentActiveView) &&
            candidate.session.alive,
      );
    }
  }

  void _detachAllViews() {
    _currentActiveView = null;
    _currentClosedView = null;
    for (final view in _views.values) {
      unawaited(view.detach());
    }
    _views.clear();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _detachAllViews();
    _extraKeys.dispose();
    super.dispose();
  }

  SessionTerminalAttachment _viewFor(PooledWorkspaceSession session) =>
      _views.putIfAbsent(
        session.id,
        () => SessionTerminalAttachment(
          session,
          active: false,
          transform: _extraKeys.transform,
          canWrite: () =>
              mounted &&
              _visible &&
              widget.task.id == session.taskId &&
              widget.task.workspaceId == session.workspaceId &&
              _controller.canWrite(session),
        ),
      );

  Future<void> _createSession() async {
    final current = ref.read(
      workbenchTerminalControllerProvider(widget.task.id),
    );
    if (!current.canCreateSession) return;
    final taskId = widget.task.id;
    final workspaceId = widget.task.workspaceId;
    final controller = _controller;
    controller.setCreating(true);
    try {
      final session = await createAgentTerminalSession(
        ref,
        workspaceId,
        taskId: taskId,
      );
      if (mounted &&
          widget.task.id == taskId &&
          widget.task.workspaceId == workspaceId &&
          controller.inScope(session)) {
        controller.selectSession(session.id);
      }
    } on WorkspaceSessionException catch (e) {
      if (mounted) AppToast.info(context, e.message);
    } catch (e) {
      if (mounted) AppToast.info(context, '新建会话失败：$e');
    } finally {
      if (mounted && widget.task.id == taskId) {
        controller.setCreating(false);
      }
    }
  }

  Future<void> _closeSession(PooledWorkspaceSession session) async {
    final controller = _controller;
    if (!controller.inScope(session)) return;
    controller.markExplicitClose(session.id);
    await session.close();
  }

  void _toggleKeyboard(FocusNode node) {
    if (node.hasFocus) {
      node.unfocus();
    } else {
      node.requestFocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(
      workbenchTerminalControllerProvider(widget.task.id),
    );
    final controller = _controller;

    _visible =
        widget.active &&
        _appForeground &&
        (ModalRoute.isCurrentOf(context) ?? true);

    _views.removeWhere((id, view) {
      if (state.sessions.contains(view.session) ||
          identical(state.closedSession, view.session)) {
        return false;
      }
      unawaited(view.detach());
      return true;
    });

    if (state.isEmpty) {
      _currentActiveView = null;
      _currentClosedView = null;
      return _empty(context, state);
    }

    final displayed = state.displayedSession;
    final view = displayed == null ? null : _viewFor(displayed);
    final isClosedHistory = state.isViewingClosedHistory && view != null;
    _currentActiveView = isClosedHistory ? null : view;
    _currentClosedView = isClosedHistory ? view : null;

    if (isClosedHistory && _visible) {
      view.catchUp();
    }
    for (final candidate in _views.values) {
      candidate.setActive(
        _visible &&
            identical(candidate, _currentActiveView) &&
            candidate.session.alive,
      );
    }

    // 与工作区终端页共用「终端字号」设置。
    final fontSize = ref.watch(terminalFontSizeProvider);
    return Container(
      color: const Color(0xFF14161B),
      child: SafeArea(
        top: false,
        child: Column(
          children: [
            SizedBox(
              height: 36,
              child: Row(
                children: [
                  Expanded(
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      itemCount:
                          state.sessions.length + (isClosedHistory ? 1 : 0),
                      separatorBuilder: (_, __) => const SizedBox(width: 6),
                      itemBuilder: (context, index) {
                        if (isClosedHistory && index == state.sessions.length) {
                          return _ClosedSessionChip(
                            name: displayed!.name,
                            onDismiss: controller.dismissClosedHistory,
                          );
                        }
                        final session = state.sessions[index];
                        return SessionChip(
                          session: session,
                          selected: identical(session, view?.session),
                          onTap: () => controller.selectSession(session.id),
                          onClose: () => _closeSession(session),
                        );
                      },
                    ),
                  ),
                  if (state.canExec)
                    IconButton(
                      tooltip: '新建当前话题的共享终端',
                      icon: const Icon(
                        LucideIcons.plus,
                        size: 18,
                        color: Colors.white70,
                      ),
                      onPressed: state.canCreateSession ? _createSession : null,
                    ),
                ],
              ),
            ),
            if (view == null)
              const Expanded(
                child: Center(
                  child: Text(
                    '原命令已结束或会话已变化，请选择会话',
                    style: TextStyle(color: Colors.white70),
                  ),
                ),
              )
            else ...[
              AiSessionStatusBar(
                view: view,
                onDismissClosed: isClosedHistory
                    ? controller.dismissClosedHistory
                    : null,
              ),
              Expanded(
                child: TerminalSelectionPageLock(
                  controller: view.controller,
                  child: MediaQuery.removePadding(
                    // xterm 用 MediaQuery.padding 当内边距（为全屏终端设计）；嵌在页面中
                    // 时会把状态栏高度算进来，顶部留白、底部行被挤出可视区。
                    context: context,
                    removeTop: true,
                    removeBottom: true,
                    removeLeft: true,
                    removeRight: true,
                    child: TerminalView(
                      view.terminal,
                      key: ObjectKey(view),
                      readOnly: isClosedHistory,
                      onPaste: isClosedHistory
                          ? null
                          : () => view.pasteClipboard(context),
                      controller: view.controller,
                      scrollController: view.scrollController,
                      focusNode: view.focusNode,
                      textStyle: TerminalStyle(fontSize: fontSize),
                      padding: const EdgeInsets.all(8),
                    ),
                  ),
                ),
              ),
              if (!isClosedHistory)
                TerminalExtraKeysBar(
                  controller: _extraKeys,
                  terminal: view.terminal,
                  onCopy: () => copyTerminalSelection(
                    context,
                    view.terminal,
                    view.controller,
                  ),
                  onPaste: () => view.pasteClipboard(context),
                  onToggleKeyboard: () => _toggleKeyboard(view.focusNode),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _empty(BuildContext context, WorkbenchTerminalState state) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.35);
    if (!state.canExec) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(LucideIcons.terminal, size: 40, color: muted),
              const SizedBox(height: 12),
              Text(
                state.unavailableReason ?? '当前工作区不支持命令执行',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(color: muted),
              ),
            ],
          ),
        ),
      );
    }
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(LucideIcons.terminal, size: 40, color: muted),
          const SizedBox(height: 12),
          Text(
            '当前话题还没有终端\n新建后，你和 AI 可以共用这个终端',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(color: muted),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: state.canCreateSession ? _createSession : null,
            icon: const Icon(LucideIcons.plus, size: 16),
            label: const Text('新建会话'),
          ),
        ],
      ),
    );
  }
}

class _ClosedSessionChip extends StatelessWidget {
  const _ClosedSessionChip({required this.name, required this.onDismiss});

  final String name;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.only(left: 10, right: 6),
      decoration: BoxDecoration(
        color: Colors.white12,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.white24),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(LucideIcons.history, size: 13, color: Colors.white54),
          const SizedBox(width: 6),
          Text(
            '已关闭 · $name',
            style: const TextStyle(fontSize: 13, color: Colors.white70),
          ),
          const SizedBox(width: 4),
          GestureDetector(
            onTap: onDismiss,
            child: const Icon(LucideIcons.x, size: 13, color: Colors.white54),
          ),
        ],
      ),
    );
  }
}
