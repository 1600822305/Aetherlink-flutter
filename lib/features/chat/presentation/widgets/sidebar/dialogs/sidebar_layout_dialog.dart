// Sidebar layout dialog — compact layout with live preview.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/features/chat/application/sidebar/sidebar_settings_controller.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/sidebar_settings.dart';

Future<void> showSidebarLayoutDialog(
  BuildContext context,
  WidgetRef ref,
) async {
  final original = ref.read(sidebarSettingsControllerProvider);
  final controller = ref.read(sidebarSettingsControllerProvider.notifier);
  final save = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const _SidebarLayoutDialog(),
  );
  if (save == true) {
    controller.saveSidebarLayout();
  } else {
    controller.previewSidebarLayout(original);
  }
}

class _SidebarLayoutDialog extends ConsumerWidget {
  const _SidebarLayoutDialog();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isWide = isWideSidebarLayout(screenWidth);
    final settings = ref.watch(sidebarSettingsControllerProvider);
    final controller = ref.read(sidebarSettingsControllerProvider.notifier);
    final mode = settings.sidebarDisplayMode;
    final settingsLayout = settings.settingsLayoutMode;
    final floating = !isWide && mode == SidebarDisplayMode.floating;
    final automatic = floating && settings.floatingSidebarWidth == null;
    final (minWidth, maxWidth) = sidebarWidthBounds(screenWidth, mode);
    final width = floating
        ? settings.floatingSidebarWidth ??
              defaultFloatingSidebarWidth(screenWidth)
        : settings.sidebarWidth;
    final display = width.clamp(minWidth, maxWidth).toDouble();
    void applyWidth(double? value) {
      controller.previewSidebarLayout(
        floating
            ? settings.copyWith(floatingSidebarWidth: value)
            : settings.copyWith(sidebarWidth: value!),
      );
    }

    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      backgroundColor: theme.colorScheme.surface,
      titlePadding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
      contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      actionsPadding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      title: Text(
        '侧边栏布局',
        style: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w600,
          color: theme.colorScheme.onSurface,
        ),
      ),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── 显示方式 ──────────────────────────────
          _SectionRow(
            label: '显示方式',
            hint: isWide
                ? '宽屏默认分栏，此项仅用于窄屏'
                : switch (mode) {
                    SidebarDisplayMode.overlay => '抽屉覆盖主页面',
                    SidebarDisplayMode.push => '抽屉推开主页面',
                    SidebarDisplayMode.floating => '主页面缩小为圆角卡片',
                  },
            muted: muted,
          ),
          const SizedBox(height: 6),
          SegmentedButton<SidebarDisplayMode>(
            showSelectedIcon: false,
            style: _segmentedStyle(theme),
            segments: [
              for (final v in SidebarDisplayMode.values)
                ButtonSegment<SidebarDisplayMode>(
                  value: v,
                  label: Text(v.label, style: const TextStyle(fontSize: 13)),
                ),
            ],
            selected: {mode},
            onSelectionChanged: (sel) => controller.previewSidebarLayout(
              settings.copyWith(sidebarDisplayMode: sel.first),
            ),
          ),

          const SizedBox(height: 14),

          // ── 设置布局 ──────────────────────────────
          _SectionRow(
            label: '设置布局',
            hint: settingsLayout == SettingsLayoutMode.compact
                ? '手风琴展开收起'
                : '点击分组进入',
            muted: muted,
          ),
          const SizedBox(height: 6),
          SegmentedButton<SettingsLayoutMode>(
            showSelectedIcon: false,
            style: _segmentedStyle(theme),
            segments: [
              for (final v in SettingsLayoutMode.values)
                ButtonSegment<SettingsLayoutMode>(
                  value: v,
                  label: Text(v.label, style: const TextStyle(fontSize: 13)),
                ),
            ],
            selected: {settingsLayout},
            onSelectionChanged: (sel) => controller.previewSidebarLayout(
              settings.copyWith(settingsLayoutMode: sel.first),
            ),
          ),

          const SizedBox(height: 14),

          // ── 宽度 ─────────────────────────────────
          _SectionRow(label: '宽度', hint: '${display.round()}px', muted: muted),
          SliderTheme(
            data: SliderThemeData(
              overlayShape: SliderComponentShape.noOverlay,
              trackHeight: 3,
            ),
            child: Slider(
              value: display,
              min: minWidth,
              max: maxWidth,
              onChanged: applyWidth,
            ),
          ),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              if (floating)
                _PresetChip(
                  label: '自动',
                  selected: automatic,
                  onTap: () => applyWidth(null),
                ),
              for (final p in kSidebarWidthPresets)
                if (p >= minWidth && p <= maxWidth)
                  _PresetChip(
                    label: '${p.round()}',
                    selected: !automatic && display.round() == p.round(),
                    onTap: () => applyWidth(p),
                  ),
            ],
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('保存'),
        ),
      ],
    );
  }

  ButtonStyle _segmentedStyle(ThemeData theme) {
    return ButtonStyle(
      visualDensity: VisualDensity.compact,
      minimumSize: const WidgetStatePropertyAll(Size(48, 40)),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      padding: WidgetStateProperty.all(
        const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      ),
    );
  }
}

/// Section header: label on the left, hint text on the right.
class _SectionRow extends StatelessWidget {
  const _SectionRow({
    required this.label,
    required this.hint,
    required this.muted,
  });

  final String label;
  final String hint;
  final Color muted;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: Theme.of(context).colorScheme.onSurface,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            hint,
            textAlign: TextAlign.end,
            style: TextStyle(fontSize: 11, color: muted),
          ),
        ),
      ],
    );
  }
}

/// Compact preset chip (smaller than ChoiceChip).
class _PresetChip extends StatelessWidget {
  const _PresetChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: selected
              ? theme.colorScheme.primary.withValues(alpha: 0.12)
              : (isDark
                    ? Colors.white10
                    : Colors.black.withValues(alpha: 0.04)),
          borderRadius: BorderRadius.circular(6),
          border: selected
              ? Border.all(
                  color: theme.colorScheme.primary.withValues(alpha: 0.4),
                )
              : null,
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
            color: selected
                ? theme.colorScheme.primary
                : theme.colorScheme.onSurface,
          ),
        ),
      ),
    );
  }
}
