import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/app/di/markdown_access.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_task_selectors.dart';
import 'package:aetherlink_flutter/features/agent/application/workbench_file_providers.dart';
import 'package:aetherlink_flutter/features/agent/application/workbench_files.dart';
import 'package:aetherlink_flutter/shared/widgets/app_toast.dart';

class CompletedHtmlPreviews extends ConsumerWidget {
  const CompletedHtmlPreviews({
    required this.taskId,
    required this.eventId,
    super.key,
  });

  final String taskId;
  final String eventId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(htmlFilePreviewEnabledProvider)) {
      return const SizedBox.shrink();
    }
    final files = ref.watch(
      completedHtmlFilesProvider(taskId).select((m) => m[eventId]),
    );
    if (files == null) return const SizedBox.shrink();
    return Wrap(
      spacing: 8,
      children: [
        for (final file in files)
          AgentHtmlPreviewButton(
            key: ValueKey((file.path, file.seq)),
            taskId: taskId,
            file: file,
          ),
      ],
    );
  }
}

class AgentHtmlPreviewButton extends ConsumerStatefulWidget {
  const AgentHtmlPreviewButton({
    required this.taskId,
    required this.file,
    this.iconOnly = false,
    super.key,
  });

  final String taskId;
  final AgentFileEntry file;
  final bool iconOnly;

  @override
  ConsumerState<AgentHtmlPreviewButton> createState() =>
      _AgentHtmlPreviewButtonState();
}

class _AgentHtmlPreviewButtonState
    extends ConsumerState<AgentHtmlPreviewButton> {
  bool _isLoading = false;

  Future<void> _preview() async {
    if (_isLoading) return;
    final file = widget.file;
    final taskId = widget.taskId;
    final task = agentTaskProvider(taskId);
    final workspaceId = ref.read(task)?.workspaceId;
    if (workspaceId == null) {
      AppToast.info(context, '无法定位任务工作区');
      return;
    }
    setState(() => _isLoading = true);
    try {
      final html = await ref.read(
        agentFileContentProvider((workspaceId, file.path, file.seq)).future,
      );
      if (!mounted ||
          ModalRoute.of(context)?.isCurrent == false ||
          widget.taskId != taskId ||
          !ref.read(htmlFilePreviewEnabledProvider) ||
          ref.read(task)?.workspaceId != workspaceId ||
          widget.file.seq != file.seq ||
          widget.file.path != file.path) {
        return;
      }
      if (!isHtmlPreviewable(file.ext, html)) {
        AppToast.info(context, '文件中没有可预览的 HTML 标签');
        return;
      }
      await Navigator.of(
        context,
      ).push(htmlFilePreviewRoute(context, ref, html));
    } catch (error) {
      if (mounted) AppToast.error(context, '无法预览 ${file.name} · $error');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!ref.watch(htmlFilePreviewEnabledProvider)) {
      return const SizedBox.shrink();
    }
    final icon = _isLoading
        ? const SizedBox.square(
            dimension: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : const Icon(LucideIcons.play, size: 17);
    if (widget.iconOnly) {
      return IconButton(tooltip: '预览 HTML', icon: icon, onPressed: _preview);
    }
    return TextButton.icon(
      onPressed: _preview,
      icon: icon,
      label: Text(
        '预览 ${widget.file.path}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}
