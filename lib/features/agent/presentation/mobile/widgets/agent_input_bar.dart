import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/app/di/agent_terminal_access.dart';
import 'package:aetherlink_flutter/app/di/message_selection_access.dart';
import 'package:aetherlink_flutter/app/di/model_selector_access.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_providers.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_task_runner.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_event.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_task.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/widgets/agent_attachment_menu.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/widgets/agent_mode_picker.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/widgets/agent_send_actions.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/widgets/agent_status.dart';
import 'package:aetherlink_flutter/shared/widgets/app_toast.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_completion_settling.dart';

/// 底部输入区（UI 稿输入区，已拍板）：与普通聊天输入框同款视觉——
/// 圆角纸面卡片，上层无边框文本区域，下层单独一行按钮工具条
/// （左：＋附件、模式快切 Code/Ask/Plan、思考档位；右：发送/中断变形按钮，
/// §五打断交互）。
class AgentInputBar extends ConsumerStatefulWidget {
  const AgentInputBar({this.task, super.key});

  /// null = 干净新话题（草稿态）：发第一条消息才开始任务，
  /// 此时发送直接发（没有可打断的执行，不弹三选面板）。
  final AgentTask? task;

  @override
  ConsumerState<AgentInputBar> createState() => _AgentInputBarState();
}

class _AgentInputBarState extends ConsumerState<AgentInputBar> {
  /// 操作触发时的最新任务：本栏只在状态 / 模式 / 工作区变化时重建，
  /// 构建时拿到的快照里轮数 / token 可能已过时，交给 runner copyWith
  /// 写回会覆盖新值，所以回调里一律现读。
  AgentTask? _freshTask() {
    final task = widget.task;
    if (task == null) return null;
    return ref.read(agentTaskProvider(task.id)) ?? task;
  }

  bool _stillBound(AgentTask? task) {
    if (!mounted || task?.id != widget.task?.id) return false;
    if (task == null) return true;
    if (widget.task?.workspaceId == task.workspaceId &&
        ref.read(agentTasksProvider.notifier).acceptsSubmission(task)) {
      return true;
    }
    AppToast.warning(context, '话题或工作区已变化，请重新操作');
    return false;
  }

  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  bool _hasText = false;
  bool _isSubmitting = false;
  String? _adoptingDraftId;
  // 模式 chip 与侧边栏「执行设置」同源：无话题时取全局默认模式（持久化），
  // 有话题时跟话题自身模式走。
  late AgentSessionMode _mode =
      widget.task?.mode ??
      ref.read(agentUiSettingsControllerProvider).defaultMode;
  final List<AgentUserAttachment> _attachments = [];
  String _lastText = '';

  @override
  void initState() {
    super.initState();
    _controller.addListener(() {
      final text = _controller.text;
      final has = text.trim().isNotEmpty || _attachments.isNotEmpty;
      if (has != _hasText) setState(() => _hasText = has);
      // 刚敲出一个 @（光标处新增字符）→ 弹工作区文件搜索浮层。
      if (text.length == _lastText.length + 1) {
        final sel = _controller.selection;
        if (sel.isCollapsed &&
            sel.baseOffset > 0 &&
            text[sel.baseOffset - 1] == '@') {
          _onAtTyped(sel.baseOffset);
        }
      }
      _lastText = text;
    });
    // 复制面板「引用到输入框」走聊天同一个钩子，智能体页挂载时由本输入框承接。
    ChatInputBar.registerInsertTextHook(_insertText);
  }

  void _insertText(String content) {
    final value = _controller.value;
    final text = value.text;
    final selection = value.selection;
    final start = selection.isValid ? selection.start : text.length;
    final end = selection.isValid ? selection.end : text.length;
    _controller.value = TextEditingValue(
      text: text.replaceRange(start, end, content),
      selection: TextSelection.collapsed(offset: start + content.length),
    );
    _focusNode.requestFocus();
  }

  @override
  void didUpdateWidget(covariant AgentInputBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.task?.id != widget.task?.id ||
        oldWidget.task?.workspaceId != widget.task?.workspaceId) {
      if (widget.task?.id != _adoptingDraftId || _adoptingDraftId == null) {
        _attachments.clear();
        _hasText = _controller.text.trim().isNotEmpty;
      }
      _adoptingDraftId = null;
    }
    // 切话题 / 任务模式外部变更（如 Plan→Code 一键转）时同步 chip。
    final mode = widget.task?.mode;
    if (mode != null && mode != oldWidget.task?.mode && mode != _mode) {
      setState(() => _mode = mode);
    }
  }

  @override
  void dispose() {
    ChatInputBar.unregisterInsertTextHook(_insertText);
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  String? get _workspaceId {
    final task = _freshTask();
    if (task != null) return task.workspaceId;
    final profileId = ref.read(selectedAgentProfileIdProvider);
    return ref
        .read(agentProfilesProvider)
        .where((p) => p.id == profileId)
        .firstOrNull
        ?.workspaceId;
  }

  void _addAttachments(List<AgentUserAttachment> attachments) {
    if (attachments.isEmpty) return;
    setState(() {
      _attachments.addAll(attachments);
      _hasText = true;
    });
  }

  Future<void> _onAttachmentPressed() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final task = _freshTask();
    final workspaceId = _workspaceId;
    final attachments = await showAgentAttachmentMenu(
      context,
      ref,
      workspaceId: workspaceId,
      task: task,
    );
    if (!mounted ||
        task?.id != widget.task?.id ||
        workspaceId != _workspaceId) {
      return;
    }
    _addAttachments(attachments);
  }

  /// 输入框内敲 @：弹工作区文件搜索，选中后把相对路径接在 @ 后，
  /// 并把文件内容作为附件随消息发送。
  Future<void> _onAtTyped(int atEnd) async {
    final taskId = widget.task?.id;
    final workspaceId = _workspaceId;
    final attachment = await showAgentWorkspaceFilePicker(
      context,
      ref,
      workspaceId: workspaceId,
    );
    if (attachment == null ||
        !mounted ||
        taskId != widget.task?.id ||
        workspaceId != _workspaceId) {
      return;
    }
    final text = _controller.text;
    if (atEnd <= text.length && atEnd > 0 && text[atEnd - 1] == '@') {
      final inserted = '${attachment.name} ';
      _controller.value = TextEditingValue(
        text: text.replaceRange(atEnd, atEnd, inserted),
        selection: TextSelection.collapsed(offset: atEnd + inserted.length),
      );
    }
    _addAttachments([attachment]);
  }

  /// 有文字：任务执行中发送不直接发——弹三选面板（排队/立即打断并
  /// 发送/继续编辑）；草稿态/非执行中任务直接发。
  Future<void> _onSendPressed() async {
    if (_isSubmitting) return;
    final task = _freshTask();
    if (!_stillBound(task)) return;
    setState(() => _isSubmitting = true);
    try {
      await _send(task);
    } on WorkspaceSessionException catch (error) {
      if (mounted) AppToast.warning(context, error.message);
    } on StateError catch (error) {
      if (mounted) AppToast.warning(context, error.message);
    } on Object {
      if (mounted) AppToast.error(context, '发送失败，已保留输入内容');
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  Future<void> _send(AgentTask? task) async {
    final original = _controller.text;
    var text = original.trim();
    final attachments = List<AgentUserAttachment>.unmodifiable(_attachments);
    if (text.isEmpty && attachments.isEmpty) return;
    if (text.isEmpty) text = '请查看附件';
    final runner = ref.read(agentTaskRunnerProvider.notifier);

    void clearInput(String id) {
      if (!mounted || (widget.task?.id != id && _adoptingDraftId != id)) return;
      if (_controller.text == original) _controller.clear();
      setState(() {
        _attachments.removeWhere(attachments.contains);
        _hasText =
            _controller.text.trim().isNotEmpty || _attachments.isNotEmpty;
      });
    }

    if (task == null) {
      final profileId = ref.read(selectedAgentProfileIdProvider);
      final profiles = ref.read(agentProfilesProvider);
      final profile =
          profiles.where((p) => p.id == profileId).firstOrNull ??
          profiles.firstOrNull;
      if (profile == null) throw StateError('请先选择智能体');
      final created = await runner.startNewTask(
        profile: profile,
        text: text,
        mode: _mode,
        attachments: attachments,
        onDraftCreated: (draft) {
          if (!mounted ||
              widget.task != null ||
              ref.read(selectedAgentProfileIdProvider) != profileId) {
            throw StateError('智能体或话题已切换，请重新发送');
          }
          _adoptingDraftId = draft.id;
          ref.read(selectedAgentTaskIdProvider.notifier).select(draft.id);
        },
      );
      clearInput(created.id);
      return;
    }

    if (task.status == AgentTaskStatus.draft) {
      // 空白草稿话题：发第一条消息 = 定标题 + 启动引擎。
      await runner.startDraft(
        task,
        text,
        mode: _mode,
        attachments: attachments,
      );
      clearInput(task.id);
      return;
    }

    if (task.status == AgentTaskStatus.waitingInput) {
      // 等待回答：输入框承接自定义回答，建议答案在上方面板点选。
      if (attachments.isNotEmpty) {
        AppToast.warning(context, '回答暂不支持附件');
        return;
      }
      await runner.answerLatestUserQuestion(task, text);
      clearInput(task.id);
      return;
    }

    // 完成已定稿、引擎还在后台收尾：等它真正结束再按「已完成」续跑，
    // 不弹排队/打断面板（用户看到的已经是任务完成）。
    var target = task;
    if (ref.read(agentCompletionSettlingProvider(task.id))) {
      final settled = await _awaitRunEnded(task);
      if (!mounted || settled == null || !_stillBound(task)) return;
      target = settled;
    }
    final executing =
        target.status == AgentTaskStatus.running ||
        target.status == AgentTaskStatus.waitingApproval;
    if (!executing) {
      // paused/done/failed/cancelled：落消息并续跑（带上
      // chips 当前模式，中途切模式在这里生效）。
      await runner.sendMessage(
        target,
        text,
        mode: _mode,
        attachments: attachments,
      );
      clearInput(task.id);
      return;
    }
    final action = await showAgentSendActionSheet(context);
    if (action == null ||
        action == AgentSendAction.edit ||
        !_stillBound(task)) {
      return;
    }
    final latest = _freshTask()!;
    if (action == AgentSendAction.queue) {
      await runner.sendMessage(
        latest,
        text,
        queued: true,
        attachments: attachments,
      );
    } else {
      await runner.interruptAndSend(latest, text, attachments: attachments);
    }
    clearInput(task.id);
  }

  /// 等引擎本次运行真正结束（状态离开 running 且 runner 不再持有该任务），
  /// 最多 10s；超时返回当时的最新任务（仍在跑就走排队/打断面板）。
  /// 组件卸载返回 null。
  Future<AgentTask?> _awaitRunEnded(AgentTask task) async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    var latest = task;
    bool busy() =>
        latest.status == AgentTaskStatus.running ||
        ref.read(agentTaskRunnerProvider).contains(task.id);
    while (busy() && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      if (!mounted) return null;
      latest = ref.read(agentTaskProvider(task.id)) ?? latest;
    }
    return latest;
  }

  /// 无文字：点一下=暂停；长按=强制终止二次确认。
  void _onPausePressed() {
    final task = _freshTask();
    if (task != null) {
      ref.read(agentTaskRunnerProvider.notifier).pause(task.id);
    }
  }

  Future<void> _onForceStopLongPress() async {
    final task = _freshTask();
    final confirmed = await confirmAgentForceStop(context);
    if (confirmed == true && task != null && _stillBound(task)) {
      ref.read(agentTaskRunnerProvider.notifier).forceStop(task.id);
    }
  }

  Future<void> _onModeTap() async {
    if (_isSubmitting) return;
    // 先释放焦点，面板关闭后不自动顶起输入法。
    FocusManager.instance.primaryFocus?.unfocus();
    final initial = _freshTask();
    final mode = await showAgentModePicker(context, current: _mode);
    if (mode == null || !_stillBound(initial)) return;
    setState(() => _mode = mode);
    final task = _freshTask();
    if (task == null || task.status == AgentTaskStatus.draft) {
      // 新话题/草稿态：写回全局默认模式（持久化，与侧边栏执行设置同步）。
      ref.read(agentUiSettingsControllerProvider.notifier).setDefaultMode(mode);
    }
    if (task != null && task.status != AgentTaskStatus.draft) {
      // 经 runner 切模式：落审计事件 + prePlanMode 维护；运行中任务
      // 在下个安全点暂停后以新模式的工具目录自动续跑。
      await ref.read(agentTaskRunnerProvider.notifier).switchMode(task, mode);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    // 完成已定稿时视同已结束：不显示暂停/停止，直接回到发送态。
    final settling =
        widget.task != null &&
        ref.watch(agentCompletionSettlingProvider(widget.task!.id));
    final running = widget.task?.status == AgentTaskStatus.running && !settling;

    // 侧边栏「执行设置」改默认模式时同步无话题态的 chip（同源双向）。
    ref.listen(agentUiSettingsControllerProvider, (_, next) {
      if (widget.task == null && next.defaultMode != _mode) {
        setState(() => _mode = next.defaultMode);
      }
    });

    // 与普通聊天输入框同款卡片 chrome（InputBoxComposer defaultStyle：
    // 圆角 8、细边框、轻投影、纸面 surface），外围透明 + 8px gutter。
    final card = DecoratedBox(
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: isDark ? const Color(0xCC3C3C3C) : const Color(0xCCE6E6E6),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.3 : 0.1),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 72),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 已选附件 chips（可删）。
              if (_attachments.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(left: 4, top: 4),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      for (var i = 0; i < _attachments.length; i++)
                        InputChip(
                          avatar: Icon(switch (_attachments[i].kind) {
                            AgentAttachmentKind.image => LucideIcons.image,
                            AgentAttachmentKind.file => LucideIcons.fileText,
                            AgentAttachmentKind.snippet => LucideIcons.quote,
                          }, size: 14),
                          label: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 160),
                            child: Text(
                              _attachments[i].name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall,
                            ),
                          ),
                          visualDensity: VisualDensity.compact,
                          onDeleted: () => setState(() {
                            _attachments.removeAt(i);
                            _hasText =
                                _controller.text.trim().isNotEmpty ||
                                _attachments.isNotEmpty;
                          }),
                        ),
                    ],
                  ),
                ),
              // 上层：无边框文本区域。
              Padding(
                padding: const EdgeInsets.only(left: 8, right: 2),
                child: TextField(
                  controller: _controller,
                  readOnly: _isSubmitting,
                  focusNode: _focusNode,
                  minLines: 1,
                  maxLines: 5,
                  style: const TextStyle(fontSize: 16, height: 1.4),
                  decoration: InputDecoration(
                    hintText:
                        widget.task == null ||
                            widget.task!.status == AgentTaskStatus.draft
                        ? '输入指令开始任务…'
                        : widget.task!.status == AgentTaskStatus.waitingInput
                        ? '点选上方建议答案，或输入自定义回答…'
                        : '追加指令…',
                    hintStyle: const TextStyle(fontSize: 16, height: 1.4),
                    border: InputBorder.none,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(vertical: 10),
                  ),
                ),
              ),
              // 下层：单独一行按钮工具条（space-between，36px 高）。
              SizedBox(
                height: 36,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          onPressed: _isSubmitting
                              ? null
                              : _onAttachmentPressed,
                          icon: const Icon(LucideIcons.plus, size: 18),
                          padding: const EdgeInsets.all(6),
                          visualDensity: VisualDensity.compact,
                          constraints: const BoxConstraints(
                            minWidth: 32,
                            minHeight: 32,
                          ),
                        ),
                        const SizedBox(width: 2),
                        _Chip(
                          icon: _mode == AgentSessionMode.auto
                              ? LucideIcons.zap
                              : LucideIcons.keyboard,
                          label: '${agentModeLabel(_mode)} ▾',
                          color: _mode == AgentSessionMode.auto
                              ? Colors.amber.shade800
                              : null,
                          onTap: _onModeTap,
                        ),
                        const SizedBox(width: 6),
                        _Chip(
                          icon: appReasoningEffortIcon(ref),
                          // 与聊天共用全局思考档位（参数设置
                          // reasoningEffort），引擎每轮现取。图标随
                          // 档位变化，档位靠 tooltip 展示，不占输入行宽度。
                          tooltip: '思考 ${appReasoningEffortLabel(ref)}',
                          onTap: () {
                            FocusManager.instance.primaryFocus?.unfocus();
                            showAppReasoningEffortPicker(context, ref);
                          },
                        ),
                      ],
                    ),
                    if (_isSubmitting)
                      const Padding(
                        padding: EdgeInsets.all(7),
                        child: SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      )
                    else if (_hasText)
                      IconButton(
                        onPressed: _onSendPressed,
                        icon: Icon(
                          LucideIcons.send,
                          size: 18,
                          color: isDark
                              ? const Color(0xFF4CAF50)
                              : const Color(0xFF09BB07),
                        ),
                        padding: const EdgeInsets.all(6),
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints(
                          minWidth: 32,
                          minHeight: 32,
                        ),
                      )
                    else if (running)
                      GestureDetector(
                        onLongPress: _onForceStopLongPress,
                        child: IconButton(
                          onPressed: _onPausePressed,
                          icon: const Icon(
                            LucideIcons.pause,
                            size: 18,
                            color: Color(0xFFFF4D4F),
                          ),
                          padding: const EdgeInsets.all(6),
                          visualDensity: VisualDensity.compact,
                          constraints: const BoxConstraints(
                            minWidth: 32,
                            minHeight: 32,
                          ),
                        ),
                      )
                    else if (widget.task?.status == AgentTaskStatus.paused)
                      IconButton(
                        onPressed: () {
                          final task = _freshTask();
                          if (task != null && _stillBound(task)) {
                            ref
                                .read(agentTaskRunnerProvider.notifier)
                                .resume(task);
                          }
                        },
                        icon: Icon(
                          LucideIcons.play,
                          size: 18,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                        padding: const EdgeInsets.all(6),
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints(
                          minWidth: 32,
                          minHeight: 32,
                        ),
                      )
                    else if (widget.task?.status ==
                        AgentTaskStatus.waitingInput)
                      IconButton(
                        onPressed: null,
                        icon: Icon(
                          LucideIcons.circleHelp,
                          size: 18,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                        padding: const EdgeInsets.all(6),
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints(
                          minWidth: 32,
                          minHeight: 32,
                        ),
                      )
                    else
                      IconButton(
                        onPressed: null,
                        icon: Icon(
                          LucideIcons.send,
                          size: 18,
                          color: isDark
                              ? const Color(0xFF555555)
                              : const Color(0xFFCCCCCC),
                        ),
                        padding: const EdgeInsets.all(6),
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints(
                          minWidth: 32,
                          minHeight: 32,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );

    return Material(
      type: MaterialType.transparency,
      child: SafeArea(
        top: false,
        child: Padding(padding: const EdgeInsets.all(8), child: card),
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({
    required this.icon,
    required this.onTap,
    this.label,
    this.tooltip,
    this.color,
  });

  final IconData icon;

  /// 非空时在图标右侧显示文字；为空则只显示图标（如思考档位）。
  final String? label;

  /// 图标模式下的长按/悬浮提示。
  final String? tooltip;
  final VoidCallback onTap;

  /// 非空时用作醒目强调色（如 auto 模式的琥珀色）。
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final label = this.label;
    final chip = Material(
      color:
          color?.withValues(alpha: 0.14) ??
          cs.onSurface.withValues(alpha: 0.05),
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 13,
                color: color ?? cs.onSurface.withValues(alpha: 0.7),
              ),
              if (label != null) ...[
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: color ?? cs.onSurface.withValues(alpha: 0.8),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
    if (tooltip == null) return chip;
    return Tooltip(message: tooltip!, child: chip);
  }
}
