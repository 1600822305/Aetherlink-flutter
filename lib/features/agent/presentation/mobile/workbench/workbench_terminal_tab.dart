import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:xterm3/xterm.dart';
import 'package:xterm3/flutter.dart';

import 'package:aetherlink_flutter/app/di/agent_terminal_access.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_task_selectors.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_terminal_focus.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_task.dart';
import 'package:aetherlink_flutter/features/workspace/presentation/mobile/session_terminal.dart';
import 'package:aetherlink_flutter/features/workspace/presentation/mobile/terminal_extra_keys.dart';
import 'package:aetherlink_flutter/shared/widgets/app_toast.dart';

/// 工作台「终端」tab（UI 稿 §4.3）：实时围观任务绑定工作区里的 AI 终端
/// 会话——回放会话回看缓冲 + 订阅实时输出，键入直接写进会话 stdin
/// （用户可接管）。与工作区终端页共用一套会话联动组件（状态条 / 按键条 /
/// 会话 chip），并支持手动新建 / 关闭会话；关闭视图只断订阅不关会话
/// （会话生命周期归会话池 / AI 管）。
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

class _WorkbenchTerminalTabState extends ConsumerState<WorkbenchTerminalTab> {
  final Map<String, SessionTerminalAttachment> _views = {};
  String? _activeId;
  AgentTerminalTarget? _follow;
  bool _visible = false;
  final TerminalExtraKeysController _extraKeys = TerminalExtraKeysController();
  bool _creating = false;

  @override
  void initState() {
    super.initState();
    final pending = ref.read(agentTerminalFocusProvider);
    if (pending != null && pending.fresh && pending.taskId == widget.task.id) {
      _selectTarget(pending);
    }
  }

  void _selectTarget(AgentTerminalFocusRequest request) {
    _follow = request.target;
    _activeId = request.target.session.id;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        ref.read(agentTerminalFocusProvider.notifier).consume(request);
      }
    });
  }

  void _selectSession(String id) {
    setState(() {
      _follow = null;
      _activeId = id;
    });
  }

  bool _inScope(PooledWorkspaceSession session) =>
      mounted &&
      widget.active &&
      session.belongsTo(widget.task.id, widget.task.workspaceId) &&
      ref.read(agentTaskProvider(widget.task.id))?.workspaceId ==
          session.workspaceId &&
      identical(
        ref.read(agentSessionPoolManagerProvider).find(session.id),
        session,
      );

  @override
  void dispose() {
    for (final view in _views.values) {
      view.detach();
    }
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
              _visible &&
              _activeId == session.id &&
              _inScope(session) &&
              (_follow?.isCurrent ?? true),
        ),
      );

  Future<void> _createSession() async {
    if (_creating) return;
    setState(() => _creating = true);
    try {
      final session = await createAgentTerminalSession(
        ref,
        widget.task.workspaceId,
        taskId: widget.task.id,
      );
      if (_inScope(session)) _selectSession(session.id);
    } on WorkspaceSessionException catch (e) {
      if (mounted) AppToast.info(context, e.message);
    } catch (e) {
      if (mounted) AppToast.info(context, '新建会话失败：$e');
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  Future<void> _closeSession(PooledWorkspaceSession session) async {
    if (_inScope(session)) await session.close();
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
    ref.listen(agentTerminalFocusProvider, (_, next) {
      if (next != null && next.taskId == widget.task.id && next.fresh) {
        setState(() => _selectTarget(next));
      }
    });
    _visible = widget.active && (ModalRoute.isCurrentOf(context) ?? true);
    final sessions = ref.watch(agentTerminalSessionsProvider(widget.task.id));
    _views.removeWhere((id, view) {
      if (sessions.contains(view.session)) return false;
      view.detach();
      return true;
    });
    if (sessions.isEmpty) return _empty(context);

    _activeId ??= sessions.first.id;
    final active = sessions.where((s) => s.id == _activeId).firstOrNull;
    final valid = active != null && (_follow?.matches(ref) ?? true);
    final view = valid ? _viewFor(active) : null;
    for (final candidate in _views.values) {
      candidate.setActive(_visible && identical(candidate, view));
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
                      itemCount: sessions.length,
                      separatorBuilder: (_, __) => const SizedBox(width: 6),
                      itemBuilder: (context, index) => SessionChip(
                        session: sessions[index],
                        selected: identical(sessions[index], view?.session),
                        onTap: () => _selectSession(sessions[index].id),
                        onClose: () => _closeSession(sessions[index]),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '新建当前话题的共享终端',
                    icon: const Icon(
                      LucideIcons.plus,
                      size: 18,
                      color: Colors.white70,
                    ),
                    onPressed: _creating ? null : _createSession,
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
              AiSessionStatusBar(view: view),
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
                      onPaste: () => view.pasteClipboard(context),
                      controller: view.controller,
                      focusNode: view.focusNode,
                      textStyle: TerminalStyle(fontSize: fontSize),
                      padding: const EdgeInsets.all(8),
                    ),
                  ),
                ),
              ),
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

  Widget _empty(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.35);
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
            onPressed: _creating ? null : _createSession,
            icon: const Icon(LucideIcons.plus, size: 16),
            label: const Text('新建会话'),
          ),
        ],
      ),
    );
  }
}
