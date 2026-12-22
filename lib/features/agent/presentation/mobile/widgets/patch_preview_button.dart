import 'package:flutter/material.dart';

import 'package:aetherlink_flutter/shared/domain/file_patch.dart';

/// 预览直接展示待执行的补丁；不从当前磁盘反推历史改动。
class PatchPreviewButton extends StatelessWidget {
  const PatchPreviewButton({required this.args, super.key});
  final String args;

  @override
  Widget build(BuildContext context) {
    final patch = FilePatch.fromArguments(args);
    if (patch == null) return const SizedBox.shrink();
    final deleted = patch.files
        .where((f) => f.action == PatchAction.delete)
        .length;
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        icon: const Icon(Icons.difference_outlined, size: 18),
        label: Text(
          '查看补丁 · ${patch.files.length} 个文件${deleted == 0 ? '' : '（删除 $deleted 个）'}',
        ),
        onPressed: () => showModalBottomSheet<void>(
          context: context,
          showDragHandle: true,
          isScrollControlled: true,
          useSafeArea: true,
          builder: (context) => _PatchSheet(patch: patch),
        ),
      ),
    );
  }
}

class _PatchSheet extends StatelessWidget {
  const _PatchSheet({required this.patch});
  final FilePatch patch;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final rows = <({String text, bool heading})>[];
    for (final file in patch.files) {
      rows.add((text: file.label, heading: true));
      if (file.action == PatchAction.delete) {
        rows.add((text: '- 删除整个文件', heading: false));
      }
      for (final line in file.lines) {
        rows.add((text: line, heading: false));
      }
    }
    return SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * .72,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Text(
                '${patch.dryRun ? '补丁预演' : '补丁详情'} · ${patch.files.length} 个文件',
                style: theme.textTheme.titleMedium,
              ),
            ),
            Expanded(
              child: ListView.builder(
                itemCount: rows.length,
                itemBuilder: (context, index) {
                  final row = rows[index];
                  final color = row.text.startsWith('+')
                      ? (theme.brightness == Brightness.dark
                            ? Colors.green.shade300
                            : Colors.green.shade800)
                      : row.text.startsWith('-')
                      ? cs.error
                      : row.text.startsWith('@@')
                      ? cs.primary
                      : null;
                  return ColoredBox(
                    color: row.heading
                        ? cs.surfaceContainerHighest
                        : color?.withValues(alpha: .08) ?? Colors.transparent,
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: row.heading ? 10 : 2,
                      ),
                      child: Text(
                        row.text,
                        textDirection: TextDirection.ltr,
                        style: row.heading
                            ? theme.textTheme.titleSmall
                            : theme.textTheme.bodySmall?.copyWith(
                                fontFamily: 'monospace',
                                color: color,
                              ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
