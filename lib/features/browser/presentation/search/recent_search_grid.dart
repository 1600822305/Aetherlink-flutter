import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';

/// 最近搜索：两列文字格子（同小米「大家还在搜」的排布），右上角清空。
class RecentSearchGrid extends StatelessWidget {
  const RecentSearchGrid({
    super.key,
    required this.queries,
    required this.onTap,
    required this.onClear,
  });

  final List<String> queries;
  final ValueChanged<String> onTap;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    if (queries.isEmpty) return const SizedBox.shrink();
    final p = BrowserPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 4, 0),
          child: Row(
            children: [
              Text(
                '最近搜索',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: p.text,
                ),
              ),
              const Spacer(),
              IconButton(
                tooltip: '清空最近搜索',
                iconSize: 16,
                color: p.textMuted,
                visualDensity: VisualDensity.compact,
                icon: const Icon(LucideIcons.trash2),
                onPressed: onClear,
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: LayoutBuilder(
            builder: (context, box) {
              final width = (box.maxWidth - 12) / 2;
              return Wrap(
                spacing: 12,
                children: [
                  for (final q in queries)
                    SizedBox(
                      width: width,
                      child: InkWell(
                        onTap: () => onTap(q),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Text(
                            q,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: p.textSecondary,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}
