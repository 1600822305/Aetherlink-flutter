import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/agent/application/agent_checkpoint_storage_provider.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_models.dart';
import 'package:aetherlink_flutter/features/backup/domain/storage_report.dart'
    show formatStorageBytes;
import 'package:aetherlink_flutter/features/backup/presentation/storage_widgets.dart'
    show StorageCard, StorageNotice, StorageRow, StorageUsageText;
import 'package:aetherlink_flutter/features/settings/presentation/widgets/model_settings_widgets.dart';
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
  bool _isClearing = false;

  Future<void> _confirmAndClear([CheckpointStorageSummary? summary]) async {
    final target = summary == null ? '全部工作区' : '「${summary.workspaceName}」';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text('清理$target的检查点？'),
        content: const Text(
          '将删除 AetherLink 创建的 Git 检查点引用、影子索引和写前账本。清理后无法再通过这些检查点回滚文件。'
          '\n\n工作区文件、Git 分支和正常提交不受影响。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认清理'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _isClearing = true);
    try {
      if (summary == null) {
        await clearAllCheckpointStorage(ref);
      } else {
        await clearWorkspaceCheckpointStorage(ref, summary.workspaceId);
      }
      if (mounted) AppToast.success(context, '已清理$target的检查点缓存');
    } catch (e) {
      if (mounted) AppToast.error(context, '清理失败：$e');
    } finally {
      if (mounted) setState(() => _isClearing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final summariesAsync = ref.watch(agentCheckpointStorageSummariesProvider);
    final busy = _isClearing || summariesAsync.isLoading;
    void refresh() => ref.invalidate(agentCheckpointStorageSummariesProvider);

    return PopScope(
      canPop: !_isClearing,
      child: Scaffold(
        appBar: ModelSettingsAppBar(
          title: '检查点与缓存',
          onBack: () => Navigator.of(context).maybePop(),
          actions: [
            IconButton(
              tooltip: '重新统计',
              onPressed: busy ? null : refresh,
              icon: const Icon(LucideIcons.refreshCw, size: 18),
            ),
          ],
        ),
        body: SafeArea(
          top: false,
          child: summariesAsync.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (err, _) => Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('统计检查点占用失败：$err', style: theme.textTheme.bodySmall),
                    const SizedBox(height: 12),
                    FilledButton.tonal(
                      onPressed: busy ? null : refresh,
                      child: const Text('重试'),
                    ),
                  ],
                ),
              ),
            ),
            data: (summaries) {
              final totalRefs = summaries.fold<int>(
                0,
                (s, e) => s + e.gitRefCount,
              );
              final totalLedgers = summaries.fold<int>(
                0,
                (s, e) => s + e.ledgerCount,
              );
              final indexBytes = summaries.fold<int>(
                0,
                (s, e) => s + e.gitIndexBytes,
              );
              final ledgerBytes = summaries.fold<int>(
                0,
                (s, e) => s + e.ledgerBytes,
              );
              final hasAny = summaries.any((s) => s.hasAnyData);
              final hasErrors = summaries.any((s) => s.error != null);

              return ListView(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                children: [
                  StorageUsageText(
                    '${hasErrors ? '已统计' : '合计'} ${formatStorageBytes(indexBytes + ledgerBytes)}',
                  ),
                  if (busy) ...[
                    const SizedBox(height: 8),
                    LinearProgressIndicator(
                      semanticsLabel: _isClearing ? '清理中' : '统计中',
                    ),
                  ],
                  if (hasErrors) const StorageNotice('部分工作区扫描失败，合计仅包含已统计的数据。'),
                  const SizedBox(height: 16),
                  ModelSettingsCard(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: LinearProgressIndicator(
                            minHeight: 8,
                            value: indexBytes == 0
                                ? 0
                                : indexBytes / (indexBytes + ledgerBytes),
                            color: theme.colorScheme.primary,
                            backgroundColor: ledgerBytes > 0
                                ? theme.colorScheme.tertiary
                                : theme.dividerColor,
                            semanticsLabel: 'Git 影子索引占比',
                          ),
                        ),
                        const SizedBox(height: 14),
                        _UsageLine(
                          color: theme.colorScheme.primary,
                          title: 'Git 影子索引',
                          detail: '$totalRefs 条检查点引用',
                          bytes: indexBytes,
                        ),
                        const SizedBox(height: 12),
                        _UsageLine(
                          color: theme.colorScheme.tertiary,
                          title: '写前账本',
                          detail: '$totalLedgers 份账本',
                          bytes: ledgerBytes,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 22),
                  Text(
                    '工作区明细（${summaries.length}）',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 10),
                  if (summaries.isEmpty)
                    const StorageNotice('暂无已配置的工作区')
                  else
                    StorageCard(
                      child: Column(
                        children: [
                          for (final s in summaries) ...[
                            if (s != summaries.first)
                              Divider(height: 1, color: theme.dividerColor),
                            _WorkspaceStorageRow(
                              key: ValueKey(s.workspaceId),
                              summary: s,
                              onClear: busy || !s.hasAnyData
                                  ? null
                                  : () => _confirmAndClear(s),
                            ),
                          ],
                        ],
                      ),
                    ),
                  const SizedBox(height: 8),
                  const StorageNotice(
                    'Git 仓库使用影子索引，跳过 10 MB 以上的未跟踪文件。其他目录和 SAF 工作区使用本地写前账本。',
                  ),
                  const SizedBox(height: 12),
                  StorageCard(
                    child: StorageRow(
                      icon: LucideIcons.trash2,
                      label: _isClearing ? '正在清理…' : '清理全部历史检查点',
                      description: '清理后无法再通过这些检查点回滚文件。',
                      isDestructive: true,
                      onTap: busy || !hasAny ? null : () => _confirmAndClear(),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _UsageLine extends StatelessWidget {
  const _UsageLine({
    required this.color,
    required this.title,
    required this.detail,
    required this.bytes,
  });

  final Color color;
  final String title;
  final String detail;
  final int bytes;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Icon(LucideIcons.circle, size: 10, color: color),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: theme.textTheme.titleSmall),
              Text(
                detail,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        Text(formatStorageBytes(bytes), style: theme.textTheme.titleSmall),
      ],
    );
  }
}

class _WorkspaceStorageRow extends StatelessWidget {
  const _WorkspaceStorageRow({
    super.key,
    required this.summary,
    required this.onClear,
  });

  final CheckpointStorageSummary summary;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final hasError = summary.error != null;
    final accent = hasError ? cs.error : cs.primary;
    return ExpansionTile(
      shape: const Border(),
      collapsedShape: const Border(),
      tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
      childrenPadding: const EdgeInsets.fromLTRB(14, 4, 14, 6),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      leading: Container(
        width: 30,
        height: 30,
        decoration: BoxDecoration(
          color: accent.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Icon(
          hasError ? LucideIcons.triangleAlert : LucideIcons.folder,
          size: 16,
          color: accent,
        ),
      ),
      title: Text(
        summary.workspaceName,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.titleSmall?.copyWith(
          fontWeight: FontWeight.w600,
        ),
      ),
      subtitle: Text(
        [
          formatStorageBytes(summary.totalBytes),
          if (hasError)
            '扫描异常'
          else if (!summary.hasAnyData)
            '暂无缓存'
          else ...[
            if (summary.canExec) '${summary.gitRefCount} 条 Git 引用',
            '${summary.ledgerCount} 份账本',
          ],
        ].join(' · '),
        style: theme.textTheme.bodySmall?.copyWith(
          color: hasError ? cs.error : cs.onSurfaceVariant,
        ),
      ),
      children: [
        if (hasError)
          Text(
            '扫描异常：${summary.error}',
            style: theme.textTheme.bodySmall?.copyWith(color: cs.error),
          ),
        if (summary.canExec) ...[
          _UsageLine(
            color: cs.primary,
            title: 'Git 影子索引',
            detail: '${summary.gitRepoCount} 个仓库 · ${summary.gitRefCount} 条引用',
            bytes: summary.gitIndexBytes,
          ),
          const SizedBox(height: 10),
        ],
        _UsageLine(
          color: cs.tertiary,
          title: summary.canExec ? '写前账本' : 'SAF 写前账本',
          detail:
              '${summary.ledgerCount} 份账本 · ${summary.ledgerObjectCount} 个对象',
          bytes: summary.ledgerBytes,
        ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            style: TextButton.styleFrom(foregroundColor: cs.error),
            onPressed: onClear,
            icon: const Icon(LucideIcons.trash2, size: 16),
            label: const Text('清理此工作区的检查点'),
          ),
        ),
      ],
    );
  }
}
