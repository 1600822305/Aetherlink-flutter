import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/app/di/workspace_access.dart';
import 'package:aetherlink_flutter/features/workspace/domain/workspace.dart';

/// 关闭面板返回 null；只有显式选择「不绑定」才清空原来的工作区。
typedef AgentWorkspaceChoice = ({bool create, Workspace? workspace});

Future<AgentWorkspaceChoice?> pickAgentWorkspace(
  BuildContext context,
  String? selectedId,
) => showModalBottomSheet<AgentWorkspaceChoice>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  builder: (_) => _WorkspacePicker(selectedId: selectedId),
);

class _WorkspacePicker extends ConsumerStatefulWidget {
  const _WorkspacePicker({required this.selectedId});

  final String? selectedId;

  @override
  ConsumerState<_WorkspacePicker> createState() => _WorkspacePickerState();
}

class _WorkspacePickerState extends ConsumerState<_WorkspacePicker> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final workspaces = ref.watch(recentWorkspacesViewProvider);
    final results = workspaces.where((w) {
      if (w.hidden && w.id != widget.selectedId) return false;
      return _query.isEmpty ||
          w.name.toLowerCase().contains(_query) ||
          w.root.toLowerCase().contains(_query) ||
          (w.displayPath?.toLowerCase().contains(_query) ?? false);
    }).toList();
    final navigator = Navigator.of(context);
    final hasSearch = workspaces.length > 1 || _query.isNotEmpty;

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.72,
          ),
          child: ListView(
            shrinkWrap: true,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 6, bottom: 12),
                child: Text(
                  '选择工作区',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (hasSearch)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: TextField(
                    onChanged: (value) =>
                        setState(() => _query = value.trim().toLowerCase()),
                    textInputAction: TextInputAction.search,
                    decoration: InputDecoration(
                      hintText: '搜索名称或路径',
                      prefixIcon: const Icon(LucideIcons.search, size: 18),
                      filled: true,
                      fillColor: cs.surfaceContainerHighest,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                ),
              ListTile(
                onTap: () => navigator.pop<AgentWorkspaceChoice>((
                  create: true,
                  workspace: null,
                )),
                leading: Icon(LucideIcons.folderPlus, color: cs.primary),
                title: Text(
                  '选择目录并新建工作区',
                  style: TextStyle(color: cs.primary, fontSize: 15),
                ),
                trailing: const Icon(LucideIcons.chevronRight, size: 18),
              ),
              const Divider(height: 12),
              if (_query.isEmpty) _option(null),
              for (final workspace in results) _option(workspace),
              if (results.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: Text(
                    _query.isEmpty ? '暂无可选工作区' : '未找到匹配的工作区',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _option(Workspace? workspace) {
    final cs = Theme.of(context).colorScheme;
    final selected = workspace?.id == widget.selectedId;
    return ListTile(
      selected: selected,
      selectedTileColor: cs.primary.withValues(alpha: 0.08),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      leading: Icon(
        workspace == null ? LucideIcons.unlink : LucideIcons.folderTree,
        size: 20,
      ),
      title: Text(
        workspace?.name ?? '不绑定',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: workspace == null
          ? null
          : Text(
              workspace.displayPath ?? workspace.root,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
            ),
      trailing: selected ? const Icon(LucideIcons.check, size: 18) : null,
      onTap: () => Navigator.of(
        context,
      ).pop<AgentWorkspaceChoice>((create: false, workspace: workspace)),
    );
  }
}
