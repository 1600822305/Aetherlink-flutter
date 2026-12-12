import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/agent/application/agent_checkpoint_storage_provider.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_models.dart';
import 'package:aetherlink_flutter/shared/widgets/app_toast.dart';

/// 打开检查点与存储管理设置页（零时长转场）。
Future<void> showAgentCheckpointStoragePage(BuildContext context) {
  return Navigator.of(context).push(
    PageRouteBuilder<void>(
      pageBuilder: (_, _, _) => const AgentCheckpointStoragePage(),
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
    ),
  );
}

String _formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

/// 智能体检查点与缓存治理页：展示各工作区的 Git 检查点 ref / 影子索引及
/// SAF / 非 Git 写前账本空间占用，支持按工作区或一键全部清理。
class AgentCheckpointStoragePage extends ConsumerStatefulWidget {
  const AgentCheckpointStoragePage({super.key});

  @override
  ConsumerState<AgentCheckpointStoragePage> createState() =>
      _AgentCheckpointStoragePageState();
}

class _AgentCheckpointStoragePageState
    extends ConsumerState<AgentCheckpointStoragePage> {
  final Set<String> _clearingIds = {};
  bool _clearingAll = false;

  Future<void> _confirmAndClearAll() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清理全部历史检查点'),
        content: const Text(
          '将删除所有工作区中 AetherLink 创建的 Git 检查点 ref、影子索引以及非 Git / SAF 写前账本。\n\n'
          '不会修改或删除你的工作区源代码与正常 Git 提交，但清理后历史检查点将无法回滚文件。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认清理'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _clearingAll = true);
    try {
      await clearAllCheckpointStorage(ref);
      if (mounted) AppToast.success(context, '已清理全部历史检查点缓存');
    } catch (e) {
      if (mounted) AppToast.error(context, '清理失败：$e');
    } finally {
      if (mounted) setState(() => _clearingAll = false);
    }
  }

  Future<void> _confirmAndClearWorkspace(
    CheckpointStorageSummary summary,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('清理「${summary.workspaceName}」检查点'),
        content: const Text(
          '将清除该工作区下的全部 AetherLink Git 检查点 ref、影子索引与写前账本，不影响工作区代码和正常 Git 分支。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('清理'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _clearingIds.add(summary.workspaceId));
    try {
      await clearWorkspaceCheckpointStorage(ref, summary.workspaceId);
      if (mounted) {
        AppToast.success(context, '已清理「${summary.workspaceName}」的检查点缓存');
      }
    } catch (e) {
      if (mounted) AppToast.error(context, '清理失败：$e');
    } finally {
      if (mounted) setState(() => _clearingIds.remove(summary.workspaceId));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final muted = cs.onSurface.withValues(alpha: 0.55);
    final summariesAsync = ref.watch(agentCheckpointStorageSummariesProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('检查点与缓存'),
        actions: [
          IconButton(
            tooltip: '重新统计',
            onPressed: _clearingAll
                ? null
                : () => ref.invalidate(agentCheckpointStorageSummariesProvider),
            icon: const Icon(LucideIcons.refreshCw, size: 18),
          ),
        ],
      ),
      body: summariesAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('统计检查点占用失败：$err', style: theme.textTheme.bodySmall),
                const SizedBox(height: 12),
                FilledButton.tonal(
                  onPressed: () =>
                      ref.invalidate(agentCheckpointStorageSummariesProvider),
                  child: const Text('重试'),
                ),
              ],
            ),
          ),
        ),
        data: (summaries) {
          final totalRefs = summaries.fold<int>(0, (s, e) => s + e.gitRefCount);
          final totalLedgers = summaries.fold<int>(
            0,
            (s, e) => s + e.ledgerCount,
          );
          final totalBytes = summaries.fold<int>(0, (s, e) => s + e.totalBytes);
          final hasAny = summaries.any((s) => s.hasAnyData);

          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            children: [
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  border: Border.all(color: theme.dividerColor),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          LucideIcons.hardDrive,
                          size: 18,
                          color: cs.primary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '检查点存储总览',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        Text(
                          _formatBytes(totalBytes),
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: cs.primary,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Git 检查点 Ref：$totalRefs 条 · 非 Git / SAF 写前账本：$totalLedgers 份',
                      style: theme.textTheme.bodySmall?.copyWith(color: muted),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '有 Git 的工作区自动使用就地影子索引（10MB 以上未跟踪大文件自动跳过）；'
                      '纯 SAF 或无 Git 目录自动使用本地写前账本。',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: muted,
                        height: 1.4,
                      ),
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.tonalIcon(
                        onPressed: (!_clearingAll && hasAny)
                            ? _confirmAndClearAll
                            : null,
                        icon: _clearingAll
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(LucideIcons.trash2, size: 16),
                        label: Text(_clearingAll ? '正在清理…' : '一键清理全部历史检查点'),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Text(
                '按工作区明细（${summaries.length}）',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: muted,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              if (summaries.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 24),
                  child: Center(
                    child: Text(
                      '暂无已配置的工作区',
                      style: theme.textTheme.bodySmall?.copyWith(color: muted),
                    ),
                  ),
                )
              else
                for (final s in summaries) ...[
                  _WorkspaceStorageCard(
                    summary: s,
                    clearing:
                        _clearingAll || _clearingIds.contains(s.workspaceId),
                    onClear: () => _confirmAndClearWorkspace(s),
                  ),
                  const SizedBox(height: 10),
                ],
            ],
          );
        },
      ),
    );
  }
}

class _WorkspaceStorageCard extends StatelessWidget {
  const _WorkspaceStorageCard({
    required this.summary,
    required this.clearing,
    required this.onClear,
  });

  final CheckpointStorageSummary summary;
  final bool clearing;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final muted = cs.onSurface.withValues(alpha: 0.55);

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: theme.dividerColor),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        summary.workspaceName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: cs.primary.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(99),
                      ),
                      child: Text(
                        summary.canExec ? 'Git / 账本' : 'SAF 账本',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          color: cs.primary,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                if (summary.canExec)
                  Text(
                    'Git Ref：${summary.gitRefCount} 条（${summary.gitRepoCount} 个仓库，'
                    '影子索引 ${_formatBytes(summary.gitIndexBytes)}）',
                    style: theme.textTheme.labelSmall?.copyWith(color: muted),
                  ),
                Text(
                  '写前账本：${summary.ledgerCount} 份 · ${summary.ledgerObjectCount} 个对象（${_formatBytes(summary.ledgerBytes)}）',
                  style: theme.textTheme.labelSmall?.copyWith(color: muted),
                ),
                if (summary.error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      '扫描异常：${summary.error}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: cs.error,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: (!clearing && summary.hasAnyData) ? onClear : null,
            child: clearing
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('清理'),
          ),
        ],
      ),
    );
  }
}
