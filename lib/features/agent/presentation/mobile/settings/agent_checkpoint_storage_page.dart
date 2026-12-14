import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/agent/application/agent_checkpoint_storage_provider.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_models.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/settings/agent_checkpoint_workspace_card.dart';
import 'package:aetherlink_flutter/features/backup/domain/storage_report.dart';
import 'package:aetherlink_flutter/features/backup/presentation/storage_widgets.dart';
import 'package:aetherlink_flutter/features/settings/presentation/widgets/model_settings_widgets.dart';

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
///
/// 视觉与「设置 → 存储空间」一致：三级页 AppBar、合计标题、分布条卡片、
/// 带图标的行与统一的确认弹窗。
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

  bool get _busy => _clearingAll || _clearingIds.isNotEmpty;

  AgentCheckpointStorageController get _controller =>
      ref.read(agentCheckpointStorageControllerProvider.notifier);

  @override
  void initState() {
    super.initState();
    // 先展示上次结果（内存 / 本地缓存），后台再刷新。
    Future.microtask(() {
      if (mounted) _controller.refresh();
    });
  }

  Future<void> _clearAll() => confirmStorageAction(
    context,
    title: '清理全部历史检查点',
    message:
        '将删除所有工作区中 AetherLink 创建的 Git 检查点 ref、影子索引以及非 Git / SAF 写前账本。\n\n'
        '不会修改或删除工作区源代码与正常 Git 提交，但清理后历史检查点将无法回滚文件。',
    successMessage: '已清理全部历史检查点缓存',
    failurePrefix: '清理失败：',
    action: () async {
      setState(() => _clearingAll = true);
      try {
        await _controller.clearAll();
      } finally {
        if (mounted) setState(() => _clearingAll = false);
      }
    },
  );

  Future<void> _clearWorkspace(CheckpointStorageSummary summary) =>
      confirmStorageAction(
        context,
        title: '清理「${summary.workspaceName}」',
        message:
            '将清除该工作区下的全部 AetherLink Git 检查点 ref、影子索引与写前账本，'
            '不影响工作区代码和正常 Git 分支。清理后这些检查点无法再回滚。',
        successMessage: '已清理「${summary.workspaceName}」的检查点缓存',
        failurePrefix: '清理失败：',
        action: () async {
          setState(() => _clearingIds.add(summary.workspaceId));
          try {
            await _controller.clearWorkspace(summary.workspaceId);
          } finally {
            if (mounted) {
              setState(() => _clearingIds.remove(summary.workspaceId));
            }
          }
        },
      );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = ref.watch(agentCheckpointStorageControllerProvider);
    final summaries = state.summaries;
    final enabled = !_busy && !state.refreshing;
    final status = _statusLine(state);

    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: ModelSettingsAppBar(
          title: '检查点与缓存',
          onBack: () => Navigator.of(context).maybePop(),
        ),
        body: ListView(
          padding: EdgeInsets.fromLTRB(
            16,
            16,
            16,
            16 + MediaQuery.paddingOf(context).bottom,
          ),
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      StorageUsageText(
                        '合计 ${formatStorageBytes(state.totalBytes)}',
                      ),
                      if (status.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          status,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontSize: 12,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                IconButton(
                  tooltip: '完整重新统计（重新查找仓库）',
                  onPressed: enabled
                      ? () => _controller.refresh(deep: true)
                      : null,
                  icon: const Icon(LucideIcons.refreshCw, size: 16),
                ),
              ],
            ),
            if (state.refreshing || _busy) ...[
              const SizedBox(height: 8),
              const LinearProgressIndicator(),
            ],
            if (!state.loaded)
              const StorageNotice('正在读取工作区…')
            else ...[
              const SizedBox(height: 16),
              StorageCard(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: _CheckpointDistribution(summaries: summaries),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                '按工作区（${summaries.length}）',
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              if (summaries.isEmpty) const StorageNotice('暂无已配置的工作区'),
              for (final e in state.entries) ...[
                WorkspaceCheckpointCard(
                  entry: e,
                  clearing:
                      _clearingAll ||
                      _clearingIds.contains(e.summary.workspaceId),
                  onClear: !_busy && !e.gitMeasuring && e.summary.hasAnyData
                      ? () => _clearWorkspace(e.summary)
                      : null,
                  onMeasure: _busy || e.gitMeasuring
                      ? null
                      : () =>
                            _controller.measureWorkspace(e.summary.workspaceId),
                ),
                const SizedBox(height: 12),
              ],
              StorageCard(
                child: StorageRow(
                  icon: LucideIcons.trash2,
                  label: _clearingAll ? '正在清理…' : '一键清理全部历史检查点',
                  description: '删除所有工作区的检查点 ref、影子索引与写前账本',
                  isDestructive: true,
                  onTap: enabled && state.hasAnyData ? _clearAll : null,
                ),
              ),
            ],
            const StorageNotice(
              '有 Git 的工作区自动使用就地影子索引（10MB 以上未跟踪大文件自动跳过）；'
              '纯 SAF 或无 Git 目录自动使用本地写前账本。清理不会改动工作区文件与正常 Git 提交。'
              '未连接的远程工作区显示上次结果，点按后再连接统计。',
            ),
          ],
        ),
      ),
    );
  }
}

/// 合计下方的状态行：「3 分钟前统计 · 正在更新」。
String _statusLine(CheckpointStorageState state) {
  final at = state.measuredAt;
  if (at == null) return state.refreshing ? '正在统计…' : '';
  final ago = _formatAgo(DateTime.now().difference(at));
  return state.refreshing ? '$ago统计 · 正在更新' : '$ago统计';
}

String _formatAgo(Duration d) {
  if (d.inMinutes < 1) return '刚刚';
  if (d.inHours < 1) return '${d.inMinutes} 分钟前';
  if (d.inDays < 1) return '${d.inHours} 小时前';
  return '${d.inDays} 天前';
}

/// 总览卡：影子索引 / 写前账本两段占比条 + 图例 + 条目数。
class _CheckpointDistribution extends StatelessWidget {
  const _CheckpointDistribution({required this.summaries});

  final List<CheckpointStorageSummary> summaries;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final indexBytes = summaries.fold<int>(0, (s, e) => s + e.gitIndexBytes);
    final ledgerBytes = summaries.fold<int>(0, (s, e) => s + e.ledgerBytes);
    final refs = summaries.fold<int>(0, (s, e) => s + e.gitRefCount);
    final ledgers = summaries.fold<int>(0, (s, e) => s + e.ledgerCount);
    final shares = storageShares([indexBytes, ledgerBytes]);
    final segments = [
      (kCheckpointIndexColor, 'Git 影子索引', indexBytes, shares[0]),
      (kCheckpointLedgerColor, '写前账本', ledgerBytes, shares[1]),
    ];
    final muted = theme.colorScheme.onSurfaceVariant;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: SizedBox(
            width: double.infinity,
            height: 8,
            child: indexBytes + ledgerBytes == 0
                ? ColoredBox(color: theme.dividerColor)
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final (color, _, _, share) in segments)
                        if (share > 0)
                          Expanded(
                            flex: (share * 10000).round().clamp(1, 10000),
                            child: ColoredBox(color: color),
                          ),
                    ],
                  ),
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: [
            for (final (color, label, bytes, _) in segments)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(LucideIcons.circle, size: 8, color: color),
                  const SizedBox(width: 5),
                  Text(
                    '$label ${formatStorageBytes(bytes)}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontSize: 12,
                      height: 1.3,
                      color: muted,
                    ),
                  ),
                ],
              ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          '检查点 Ref $refs 条 · 写前账本 $ledgers 份',
          style: theme.textTheme.bodySmall?.copyWith(
            fontSize: 12,
            height: 1.3,
            color: muted,
          ),
        ),
      ],
    );
  }
}
