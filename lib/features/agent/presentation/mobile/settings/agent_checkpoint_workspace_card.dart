import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/agent/application/agent_checkpoint_storage_provider.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_models.dart';
import 'package:aetherlink_flutter/features/backup/domain/storage_report.dart';
import 'package:aetherlink_flutter/features/backup/presentation/storage_widgets.dart';

/// 检查点总览条与工作区卡片共用的两类占用颜色。
const kCheckpointIndexColor = Color(0xFF2563EB);
const kCheckpointLedgerColor = Color(0xFFD97706);

/// 单个工作区：信息区（名称 / 类型标签 / 占用 / 明细 / 统计状态）+ 分隔线 + 清理行。
class WorkspaceCheckpointCard extends StatelessWidget {
  const WorkspaceCheckpointCard({
    super.key,
    required this.entry,
    required this.clearing,
    required this.onClear,
    required this.onMeasure,
  });

  final CheckpointStorageEntry entry;
  final bool clearing;
  final VoidCallback? onClear;

  /// 离线卡片点按「统计」时触发（会按需建立连接）。
  final VoidCallback? onMeasure;

  CheckpointStorageSummary get summary => entry.summary;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final detailStyle = theme.textTheme.bodySmall?.copyWith(
      fontSize: 12,
      height: 1.4,
      color: cs.onSurfaceVariant,
    );
    final accent = summary.canExec
        ? kCheckpointIndexColor
        : kCheckpointLedgerColor;

    return StorageCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Icon(
                        summary.canExec
                            ? LucideIcons.gitBranch
                            : LucideIcons.folderOpen,
                        size: 16,
                        color: accent,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            summary.workspaceName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            summary.canExec ? 'Git 影子索引 + 写前账本' : 'SAF 写前账本',
                            style: detailStyle,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      formatStorageBytes(summary.totalBytes),
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                if (summary.canExec)
                  Text(
                    'Git Ref ${summary.gitRefCount} 条 · ${summary.gitRepoCount} 个仓库 · '
                    '影子索引 ${formatStorageBytes(summary.gitIndexBytes)}',
                    style: detailStyle,
                  ),
                Text(
                  '写前账本 ${summary.ledgerCount} 份 · ${summary.ledgerObjectCount} 个对象 · '
                  '${formatStorageBytes(summary.ledgerBytes)}',
                  style: detailStyle,
                ),
                if (summary.error != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    '扫描异常：${summary.error}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: detailStyle?.copyWith(color: cs.error),
                  ),
                ],
                if (summary.canExec && (entry.gitMeasuring || entry.offline))
                  _GitStatusLine(entry: entry, onMeasure: onMeasure),
              ],
            ),
          ),
          if (summary.hasAnyData || clearing) ...[
            Divider(height: 1, color: theme.dividerColor),
            StorageRow(
              icon: LucideIcons.trash2,
              label: clearing ? '正在清理…' : '清理此工作区',
              isDestructive: true,
              onTap: clearing ? null : onClear,
            ),
          ],
        ],
      ),
    );
  }
}

/// Git 部分的统计状态：统计中小转圈；远程未连接时可点按去统计。
class _GitStatusLine extends StatelessWidget {
  const _GitStatusLine({required this.entry, required this.onMeasure});

  final CheckpointStorageEntry entry;
  final VoidCallback? onMeasure;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final measuring = entry.gitMeasuring;
    final color = measuring ? cs.onSurfaceVariant : cs.primary;
    final style = theme.textTheme.bodySmall?.copyWith(
      fontSize: 12,
      height: 1.4,
      color: color,
    );
    final row = Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (measuring)
            SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(strokeWidth: 1.5, color: color),
            )
          else
            Icon(LucideIcons.wifiOff, size: 13, color: color),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              measuring ? 'Git 检查点统计中…' : '未连接 · 显示上次结果，点按统计',
              style: style,
            ),
          ),
        ],
      ),
    );
    if (measuring) return row;
    return InkWell(
      onTap: onMeasure,
      borderRadius: BorderRadius.circular(6),
      child: row,
    );
  }
}
