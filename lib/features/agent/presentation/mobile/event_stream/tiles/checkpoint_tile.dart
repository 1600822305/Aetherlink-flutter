import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/agent/application/agent_providers.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_task_runner.dart';
import 'package:aetherlink_flutter/features/agent/application/checkpoint_stats_provider.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_models.dart'
    show kMaxCheckpointRefsPerTask;
import 'package:aetherlink_flutter/features/agent/domain/agent_event.dart';
import 'package:aetherlink_flutter/shared/widgets/app_toast.dart';

/// 检查点的展示状态。
enum _CkptState {
  /// 正在按需补拍 git 快照。
  snapshotting,

  /// 可回滚（含文件 + 对话）。
  ready,

  /// 仅对话锚点（整轮未修改工作区文件，0 次 git exec，仍可回滚对话）。
  conversationOnly,

  /// 快照没完成（App 中途被杀 / 失败残留），不可回滚。
  interrupted,

  /// 快照 ref 已超出保留上限被清理。
  expired,
}

typedef _RollbackSelection = ({
  AgentRollbackMode mode,
  Map<String, List<String>>? selectedFilesByRepo,
  bool isPartial,
});

String _hhmm(DateTime t) {
  final l = t.toLocal();
  return '${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
}

String _fileSelectionKey(RollbackFileChange file) =>
    '${file.repoRoot}\x00${file.path}';

/// 检查点时间线节点（V3）：消费单次倒序 O(E) 派生 Provider 与响应式快照状态，
/// 支持纯对话锚点、可取消预览、HEAD 偏移提醒、多仓分组选择性回滚与新增文件预览。
class CheckpointTile extends ConsumerStatefulWidget {
  const CheckpointTile({required this.event, required this.taskId, super.key});

  final CheckpointEvent event;
  final String taskId;

  @override
  ConsumerState<CheckpointTile> createState() => _CheckpointTileState();
}

class _CheckpointTileState extends ConsumerState<CheckpointTile> {
  bool _busy = false;
  Completer<void>? _previewCancel;

  /// 预览时 git 报告提交已不存在 → 本地标记过期。
  bool _expiredByGit = false;

  @override
  void dispose() {
    final cancel = _previewCancel;
    if (cancel != null && !cancel.isCompleted) {
      cancel.complete();
    }
    super.dispose();
  }

  _CkptState _stateOf(CheckpointStats? stats, bool snapshotting) {
    final e = widget.event;
    if (snapshotting) return _CkptState.snapshotting;
    final hasFiles =
        e.commits.isNotEmpty || (stats?.hasEffectiveFileSnapshot ?? false);
    if (!hasFiles) {
      return e.conversationOnly
          ? _CkptState.conversationOnly
          : _CkptState.interrupted;
    }
    if (_expiredByGit || (stats != null && stats.isExpired)) {
      return _CkptState.expired;
    }
    return _CkptState.ready;
  }

  void _cancelPreview() {
    final cancel = _previewCancel;
    if (cancel != null && !cancel.isCompleted) {
      cancel.complete();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final muted = cs.onSurface.withValues(alpha: 0.5);
    final running = ref.watch(agentTaskRunnerProvider).contains(widget.taskId);
    final stats = ref.watch(
      agentTaskCheckpointStatsProvider(
        widget.taskId,
      ).select((m) => m[widget.event.id]),
    );
    final snapshotting = ref.watch(
      agentSnapshottingCheckpointsProvider.select(
        (s) => s.contains(widget.event.id),
      ),
    );
    final state = _stateOf(stats, snapshotting);
    final isSafety =
        widget.event.label == '回滚前自动快照' || widget.event.label == '回滚中断前安全快照';
    final title = stats == null
        ? '检查点 · ${_hhmm(widget.event.at)}'
        : '${isSafety ? '回滚前快照' : '检查点'} #${stats.number} · ${_hhmm(widget.event.at)}';

    final String detail;
    switch (state) {
      case _CkptState.snapshotting:
        detail = '正在按需保存工作区快照…';
      case _CkptState.interrupted:
        detail = '快照没有完成（可能是 App 中途退出），无法回滚';
      case _CkptState.expired:
        detail = '快照已超出保留上限（每仓库 $kMaxCheckpointRefsPerTask 个）被清理';
      case _CkptState.conversationOnly:
        if (stats == null || stats.messageCount == 0) {
          detail = '仅可回滚对话 · 之后还没有消息';
        } else {
          detail = '仅可回滚对话 · 之后 ${stats.messageCount} 条消息';
        }
      case _CkptState.ready:
        if (stats == null) {
          detail = widget.event.label;
        } else {
          final parts = [
            if (stats.fileCount > 0) '之后改了 ${stats.fileCount} 个文件',
            if (stats.messageCount > 0) '${stats.messageCount} 条消息',
          ];
          detail = parts.isEmpty ? '之后还没有改动' : parts.join(' · ');
        }
    }

    final actionable =
        state == _CkptState.ready || state == _CkptState.conversationOnly;
    final accent = actionable ? cs.primary : muted;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Container(
            width: 18,
            height: 18,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: actionable
                  ? cs.primary.withValues(alpha: 0.12)
                  : cs.onSurface.withValues(alpha: 0.06),
              shape: BoxShape.circle,
            ),
            child: state == _CkptState.snapshotting
                ? SizedBox(
                    width: 10,
                    height: 10,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.5,
                      color: muted,
                    ),
                  )
                : Icon(
                    isSafety ? LucideIcons.lifeBuoy : LucideIcons.flag,
                    size: 10,
                    color: accent,
                  ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: actionable
                        ? cs.onSurface.withValues(alpha: 0.75)
                        : muted,
                  ),
                ),
                Text(
                  detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontSize: 10.5,
                    color: muted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (_busy)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                if (_previewCancel != null) ...[
                  const SizedBox(width: 6),
                  TextButton(
                    onPressed: _cancelPreview,
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      minimumSize: const Size(0, 24),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      textStyle: theme.textTheme.labelSmall,
                    ),
                    child: const Text('取消'),
                  ),
                ],
              ],
            )
          else
            switch (state) {
              _CkptState.ready ||
              _CkptState.conversationOnly => FilledButton.tonal(
                onPressed: running ? null : () => _startRollback(stats, state),
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  minimumSize: const Size(0, 26),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  textStyle: theme.textTheme.labelSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                child: const Text('回滚'),
              ),
              _CkptState.snapshotting => _StateChip('快照中', color: muted),
              _CkptState.interrupted => _StateChip('不可用', color: muted),
              _CkptState.expired => const _StateChip(
                '已过期',
                color: Color(0xFFCA8A04),
              ),
            },
        ],
      ),
    );
  }

  Future<void> _startRollback(CheckpointStats? stats, _CkptState state) async {
    final task = ref
        .read(agentTasksProvider)
        .where((t) => t.id == widget.taskId)
        .firstOrNull;
    if (task == null) return;

    AgentRollbackPreview preview;
    if (state == _CkptState.conversationOnly) {
      preview = const AgentRollbackPreview(files: [], conversationOnly: true);
    } else {
      final cancel = Completer<void>();
      setState(() {
        _busy = true;
        _previewCancel = cancel;
      });
      try {
        preview = await ref
            .read(agentTaskRunnerProvider.notifier)
            .previewRollback(task, widget.event, cancelSignal: cancel.future);
      } catch (e) {
        if (mounted) {
          final canceled = cancel.isCompleted;
          setState(() {
            _busy = false;
            _previewCancel = null;
            if (!canceled && '$e'.contains('已不存在')) _expiredByGit = true;
          });
          if (!canceled) {
            _toast('回滚预览失败：$e', isError: true);
          }
        }
        return;
      }
      if (!mounted) return;
      final canceled = cancel.isCompleted;
      setState(() {
        _busy = false;
        _previewCancel = null;
      });
      if (canceled) return;
    }

    final selection = await showModalBottomSheet<_RollbackSelection>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => _RollbackPreviewSheet(
        number: stats?.number,
        at: widget.event.at,
        label: widget.event.label,
        messages: stats?.messageCount ?? 0,
        preview: preview,
        loadDiff: (file) => ref
            .read(agentTaskRunnerProvider.notifier)
            .rollbackFileDiff(task, widget.event, file),
      ),
    );
    if (selection == null || !mounted) return;

    setState(() => _busy = true);
    String? error;
    AgentRollbackResult? result;
    try {
      result = await ref
          .read(agentTaskRunnerProvider.notifier)
          .rollbackToCheckpoint(
            task,
            widget.event,
            mode: selection.mode,
            selectedFilesByRepo: selection.selectedFilesByRepo,
            isPartialFileSelection: selection.isPartial,
          );
    } catch (e) {
      error = '$e';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    _toast(
      isError: error != null,
      error != null
          ? '回滚失败：$error'
          : switch (selection.mode) {
              AgentRollbackMode.messagesOnly =>
                preview.conversationOnly ? '已回滚对话' : '已回滚对话，已提醒智能体重新确认文件',
              AgentRollbackMode.filesOnly =>
                '已还原 ${result?.files.length ?? 0} 个文件，已告知智能体',
              AgentRollbackMode.filesAndMessages =>
                selection.isPartial
                    ? '已回滚对话与 ${result?.files.length ?? 0} 个选中文件，已提醒智能体重新确认其余文件'
                    : '已回滚对话与 ${result?.files.length ?? 0} 个文件',
            },
    );
  }

  void _toast(String text, {bool isError = false}) {
    if (isError) {
      AppToast.error(context, text);
    } else {
      AppToast.success(context, text);
    }
  }
}

class _StateChip extends StatelessWidget {
  const _StateChip(this.text, {required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

/// 回滚预览面板（V3）：支持纯对话模式、HEAD 偏移提醒、大文件/截断提示、
/// 多仓库分组复选框选择性回滚与新增未跟踪文本文件预览。
class _RollbackPreviewSheet extends StatefulWidget {
  const _RollbackPreviewSheet({
    required this.number,
    required this.at,
    required this.label,
    required this.messages,
    required this.preview,
    required this.loadDiff,
  });

  final int? number;
  final DateTime at;
  final String label;
  final int messages;
  final AgentRollbackPreview preview;
  final Future<String> Function(RollbackFileChange file) loadDiff;

  @override
  State<_RollbackPreviewSheet> createState() => _RollbackPreviewSheetState();
}

class _RollbackPreviewSheetState extends State<_RollbackPreviewSheet> {
  late AgentRollbackMode _mode;
  late final Set<String> _selectedKeys;

  @override
  void initState() {
    super.initState();
    _mode = widget.preview.conversationOnly
        ? AgentRollbackMode.messagesOnly
        : AgentRollbackMode.filesAndMessages;
    _selectedKeys = {
      for (final f in widget.preview.files) _fileSelectionKey(f),
    };
  }

  void _toggleFile(RollbackFileChange file) {
    final key = _fileSelectionKey(file);
    setState(() {
      if (!_selectedKeys.remove(key)) {
        _selectedKeys.add(key);
      }
    });
  }

  void _toggleGroup(List<RollbackFileChange> groupFiles) {
    final allSelected = groupFiles.every(
      (f) => _selectedKeys.contains(_fileSelectionKey(f)),
    );
    setState(() {
      for (final f in groupFiles) {
        final key = _fileSelectionKey(f);
        if (allSelected) {
          _selectedKeys.remove(key);
        } else {
          _selectedKeys.add(key);
        }
      }
    });
  }

  void _toggleAll() => _toggleGroup(widget.preview.files);

  _RollbackSelection _buildSelection() {
    final files = widget.preview.files;
    final touchFiles = _mode != AgentRollbackMode.messagesOnly;
    if (!touchFiles || files.isEmpty || _selectedKeys.length == files.length) {
      return (mode: _mode, selectedFilesByRepo: null, isPartial: false);
    }
    final byRepo = <String, List<String>>{};
    for (final f in files) {
      if (_selectedKeys.contains(_fileSelectionKey(f))) {
        (byRepo[f.repoRoot] ??= []).add(f.path);
      }
    }
    return (mode: _mode, selectedFilesByRepo: byRepo, isPartial: true);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final muted = cs.onSurface.withValues(alpha: 0.6);
    final maxHeight = MediaQuery.of(context).size.height * 0.82;
    final preview = widget.preview;
    final files = preview.files;
    final touchFiles =
        !preview.conversationOnly && _mode != AgentRollbackMode.messagesOnly;
    final touchMessages = _mode != AgentRollbackMode.filesOnly;
    final selectedCount = _selectedKeys.length;
    final isPartial =
        touchFiles && files.isNotEmpty && selectedCount < files.length;
    final canConfirm = !touchFiles || files.isEmpty || selectedCount > 0;

    // 按仓库分组（保序），多仓库时渲染分组头与仓库级三态复选框。
    final grouped = <String, List<RollbackFileChange>>{};
    for (final f in files) {
      (grouped[f.repoRoot] ??= []).add(f);
    }
    final multiRepo = grouped.length > 1;
    final skippedTotal = preview.skippedFiles.values.fold<int>(
      0,
      (sum, list) => sum + list.length,
    );

    Widget pill(String text, {Color? color}) {
      final c = color ?? muted;
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: c.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(99),
        ),
        child: Text(
          text,
          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c),
        ),
      );
    }

    final consequence = switch (_mode) {
      AgentRollbackMode.filesAndMessages when isPartial =>
        '之后的 ${widget.messages} 条消息会被删除，仅还原勾选的 $selectedCount 个文件；'
            '未勾选文件保留当前改动，并会自动提醒智能体重新读取确认。',
      AgentRollbackMode.filesAndMessages =>
        '之后的 ${widget.messages} 条消息会被删除，文件还原到这个检查点。',
      AgentRollbackMode.filesOnly => '对话保留；会自动告诉智能体"文件已还原"，避免它以为之前的修改还在。',
      AgentRollbackMode.messagesOnly =>
        preview.conversationOnly
            ? '仅删除之后的 ${widget.messages} 条消息（该区间未修改工作区文件）。'
            : '只删除之后的 ${widget.messages} 条消息，文件保持现状；会提醒智能体先重新读取文件。',
    };

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.number == null
                          ? '回滚到此检查点'
                          : '回滚到检查点 #${widget.number}',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Text(
                    _hhmm(widget.at),
                    style: theme.textTheme.bodySmall?.copyWith(color: muted),
                  ),
                ],
              ),
              if (widget.label.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    '回到「${widget.label}」发送之前',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(color: muted),
                  ),
                ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  if (preview.conversationOnly)
                    pill('仅对话锚点', color: cs.primary)
                  else
                    pill(
                      isPartial
                          ? '已选 $selectedCount/${files.length} 个文件'
                          : '${files.length} 个文件',
                      color: cs.primary,
                    ),
                  pill('${widget.messages} 条消息'),
                  if (!preview.conversationOnly)
                    pill('回滚前自动保存', color: const Color(0xFF16A34A)),
                ],
              ),
              if (!preview.conversationOnly) ...[
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<AgentRollbackMode>(
                    showSelectedIcon: false,
                    style: SegmentedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      textStyle: theme.textTheme.labelMedium,
                    ),
                    segments: const [
                      ButtonSegment(
                        value: AgentRollbackMode.filesAndMessages,
                        label: Text('文件 + 对话'),
                      ),
                      ButtonSegment(
                        value: AgentRollbackMode.filesOnly,
                        label: Text('仅文件'),
                      ),
                      ButtonSegment(
                        value: AgentRollbackMode.messagesOnly,
                        label: Text('仅对话'),
                      ),
                    ],
                    selected: {_mode},
                    onSelectionChanged: (s) => setState(() => _mode = s.first),
                  ),
                ),
              ],
              if (touchFiles && preview.driftedRepos.isNotEmpty) ...[
                const SizedBox(height: 10),
                _WarningBanner(
                  text:
                      '仓库 ${preview.driftedRepos.join('、')} 在检查点之后发生过提交或切换分支，'
                      '回滚仅还原工作区文件内容，不会移动 HEAD。',
                ),
              ],
              if (touchFiles &&
                  (preview.truncatedRepos.isNotEmpty || skippedTotal > 0)) ...[
                const SizedBox(height: 8),
                Text(
                  [
                    if (skippedTotal > 0)
                      '已保护 $skippedTotal 个超 10MB 未跟踪大文件（回滚不会删除）',
                    if (preview.truncatedRepos.isNotEmpty) '部分仓库改动超过预览上限，已截断展示',
                  ].join(' · '),
                  style: theme.textTheme.labelSmall?.copyWith(color: muted),
                ),
              ],
              const SizedBox(height: 10),
              if (touchFiles) ...[
                if (files.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(
                      '没有检测到文件差异',
                      style: theme.textTheme.bodySmall?.copyWith(color: muted),
                    ),
                  )
                else ...[
                  Row(
                    children: [
                      SizedBox(
                        width: 24,
                        height: 24,
                        child: Checkbox(
                          tristate: true,
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize:
                              MaterialTapTargetSize.shrinkWrap,
                          value: selectedCount == files.length
                              ? true
                              : selectedCount == 0
                              ? false
                              : null,
                          onChanged: (_) => _toggleAll(),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '全选（$selectedCount/${files.length}）',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: muted,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final entry in grouped.entries) ...[
                          if (multiRepo)
                            _RepoGroupHeader(
                              repoName: entry.value.first.repoName.isNotEmpty
                                  ? entry.value.first.repoName
                                  : entry.key,
                              selectedCount: entry.value
                                  .where(
                                    (f) => _selectedKeys.contains(
                                      _fileSelectionKey(f),
                                    ),
                                  )
                                  .length,
                              totalCount: entry.value.length,
                              onToggle: () => _toggleGroup(entry.value),
                            ),
                          for (final file in entry.value)
                            _FileRow(
                              file: file,
                              selected: _selectedKeys.contains(
                                _fileSelectionKey(file),
                              ),
                              onToggle: () => _toggleFile(file),
                              loadDiff: widget.loadDiff,
                              indented: multiRepo,
                            ),
                        ],
                      ],
                    ),
                  ),
                ],
              ],
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: cs.onSurface.withValues(alpha: 0.04),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '$consequence'
                  '${touchFiles ? '\n回滚前会自动保存当前状态，之后可以再滚回来；.gitignore 里的文件（如 build/、.env）不受影响。' : ''}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontSize: 11.5,
                    height: 1.45,
                    color: muted,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('取消'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 2,
                    child: FilledButton(
                      onPressed: canConfirm
                          ? () => Navigator.of(context).pop(_buildSelection())
                          : null,
                      child: Text(switch ((touchFiles, touchMessages)) {
                        (true, true) =>
                          files.isEmpty
                              ? '回滚对话与文件'
                              : isPartial
                              ? '回滚对话与 $selectedCount 个文件'
                              : '回滚对话与 ${files.length} 个文件',
                        (true, false) =>
                          files.isEmpty ? '回滚文件' : '回滚 $selectedCount 个文件',
                        _ => '回滚对话',
                      }),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _WarningBanner extends StatelessWidget {
  const _WarningBanner({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    const accent = Color(0xFFB45309);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFFFEF3C7),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: accent.withValues(alpha: 0.25)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 1),
            child: Icon(LucideIcons.triangleAlert, size: 14, color: accent),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.bodySmall?.copyWith(
                fontSize: 11.5,
                height: 1.4,
                color: accent,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RepoGroupHeader extends StatelessWidget {
  const _RepoGroupHeader({
    required this.repoName,
    required this.selectedCount,
    required this.totalCount,
    required this.onToggle,
  });

  final String repoName;
  final int selectedCount;
  final int totalCount;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return InkWell(
      onTap: onToggle,
      child: Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 2),
        child: Row(
          children: [
            SizedBox(
              width: 24,
              height: 24,
              child: Checkbox(
                tristate: true,
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                value: selectedCount == totalCount
                    ? true
                    : selectedCount == 0
                    ? false
                    : null,
                onChanged: (_) => onToggle(),
              ),
            ),
            const SizedBox(width: 6),
            Icon(
              LucideIcons.gitBranch,
              size: 12,
              color: cs.onSurface.withValues(alpha: 0.6),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                repoName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            Text(
              '$selectedCount/$totalCount',
              style: theme.textTheme.labelSmall?.copyWith(
                color: cs.onSurface.withValues(alpha: 0.5),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FileRow extends StatelessWidget {
  const _FileRow({
    required this.file,
    required this.selected,
    required this.onToggle,
    required this.loadDiff,
    this.indented = false,
  });

  final RollbackFileChange file;
  final bool selected;
  final VoidCallback onToggle;
  final Future<String> Function(RollbackFileChange file) loadDiff;
  final bool indented;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (badge, color, action) = switch (file.kind) {
      RollbackFileKind.added => ('A', Colors.green, '回滚将删除'),
      RollbackFileKind.modified => ('M', Colors.orange, '回滚将还原'),
      RollbackFileKind.deleted => ('D', Colors.red, '回滚将恢复'),
    };
    return Padding(
      padding: EdgeInsets.only(left: indented ? 16 : 0),
      child: Row(
        children: [
          SizedBox(
            width: 24,
            height: 24,
            child: Checkbox(
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              value: selected,
              onChanged: (_) => onToggle(),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: InkWell(
              onTap: () => _showDiff(context),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    Container(
                      width: 18,
                      height: 18,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        badge,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: color,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        file.path,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: selected
                              ? null
                              : theme.colorScheme.onSurface.withValues(
                                  alpha: 0.45,
                                ),
                        ),
                      ),
                    ),
                    if (file.insertions != null || file.deletions != null) ...[
                      const SizedBox(width: 8),
                      if ((file.insertions ?? 0) > 0)
                        Text(
                          '+${file.insertions}',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: Colors.green,
                            fontFamily: 'monospace',
                          ),
                        ),
                      if ((file.insertions ?? 0) > 0 &&
                          (file.deletions ?? 0) > 0)
                        const SizedBox(width: 4),
                      if ((file.deletions ?? 0) > 0)
                        Text(
                          '-${file.deletions}',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: Colors.red,
                            fontFamily: 'monospace',
                          ),
                        ),
                    ],
                    const SizedBox(width: 8),
                    Text(
                      action,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurface.withValues(
                          alpha: 0.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showDiff(BuildContext context) async {
    final theme = Theme.of(context);
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          file.path.split('/').last,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        content: SizedBox(
          width: double.maxFinite,
          child: FutureBuilder<String>(
            future: loadDiff(file),
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return Text('取 diff 失败：${snapshot.error}');
              }
              if (!snapshot.hasData) {
                return const SizedBox(
                  height: 80,
                  child: Center(child: CircularProgressIndicator()),
                );
              }
              final diff = snapshot.data!.trim();
              if (diff.isEmpty) {
                return const Text('（无可展示的文本差异）');
              }
              return SingleChildScrollView(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Text(
                    diff,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                      height: 1.4,
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }
}
