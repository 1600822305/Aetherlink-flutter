import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/app/di/workspace_access.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_providers.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_profile.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/settings/agent_workspace_picker.dart';
import 'package:aetherlink_flutter/features/settings/presentation/widgets/model_settings_widgets.dart';
import 'package:aetherlink_flutter/features/workspace/presentation/mobile/file_ops/primary_terminal_sheet.dart';

/// [profile] 为 null 时是新建智能体。
Future<void> showAgentProfileEditPage(
  BuildContext context, {
  AgentProfile? profile,
}) {
  return Navigator.of(context).push(
    PageRouteBuilder<void>(
      pageBuilder: (_, _, _) => AgentProfileEditPage(profile: profile),
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
    ),
  );
}

class AgentProfileEditPage extends ConsumerStatefulWidget {
  const AgentProfileEditPage({this.profile, super.key});

  final AgentProfile? profile;

  @override
  ConsumerState<AgentProfileEditPage> createState() =>
      _AgentProfileEditPageState();
}

class _AgentProfileEditPageState extends ConsumerState<AgentProfileEditPage> {
  late final TextEditingController _name = TextEditingController(
    text: widget.profile?.name ?? '',
  );
  late String _emoji = widget.profile?.emoji ?? '🤖';
  late final TextEditingController _prompt = TextEditingController(
    text: widget.profile?.systemPrompt ?? '',
  );
  late final Set<AgentToolGroup> _tools = {
    ...widget.profile?.tools ?? {AgentToolGroup.fileEditor},
  };
  late String? _workspaceId = widget.profile?.workspaceId;
  late String? _workspaceName = widget.profile?.workspaceName;

  bool get _isNew => widget.profile == null;

  Future<void> _pickWorkspace() async {
    FocusScope.of(context).unfocus();
    final choice = await pickAgentWorkspace(context, _workspaceId);
    if (!mounted || choice == null) return;
    var workspace = choice.workspace;
    if (choice.create) {
      workspace = await pickFolderWithTerminalPicker(
        context,
        ref,
        switchTo: false,
      );
      if (workspace == null || !mounted) return;
    }
    setState(() {
      _workspaceId = workspace?.id;
      _workspaceName = workspace?.name;
    });
  }

  Future<void> _editEmoji() async {
    var emoji = _emoji;
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('更换头像', style: TextStyle(fontSize: 16)),
        content: TextFormField(
          initialValue: emoji,
          onChanged: (value) => emoji = value,
          autofocus: true,
          textAlign: TextAlign.center,
          maxLength: 2,
          style: const TextStyle(fontSize: 28),
          decoration: InputDecoration(
            counterText: '',
            isDense: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(emoji.trim()),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    if (result == null || !mounted) return;
    setState(() => _emoji = result.isEmpty ? '🤖' : result);
  }

  @override
  void dispose() {
    _name.dispose();
    _prompt.dispose();
    super.dispose();
  }

  bool _saving = false;

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty || _saving) return;
    setState(() => _saving = true);
    final base =
        widget.profile ??
        AgentProfile(
          id: 'agent-${DateTime.now().millisecondsSinceEpoch}',
          name: name,
          emoji: _emoji,
          systemPrompt: _prompt.text.trim(),
          tools: _tools,
        );
    try {
      await ref
          .read(agentProfilesProvider.notifier)
          .upsert(
            base.copyWith(
              name: name,
              emoji: _emoji,
              systemPrompt: _prompt.text.trim(),
              tools: _tools,
              workspaceId: _workspaceId,
              workspaceName: _workspaceName,
            ),
          );
    } on Object {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('档案保存失败，请重试')));
      }
      return;
    }
    if (!mounted) return;
    if (_isNew) {
      ref.read(selectedAgentProfileIdProvider.notifier).select(base.id);
    }
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: ModelSettingsAppBar(
        title: _isNew ? '创建智能体' : '编辑智能体',
        onBack: () => Navigator.of(context).maybePop(),
        actions: [
          ValueListenableBuilder(
            valueListenable: _name,
            builder: (_, value, _) => TextButton(
              onPressed: _saving || value.text.trim().isEmpty ? null : _save,
              child: Text(
                _isNew ? '创建' : '保存',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: ListView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: EdgeInsets.fromLTRB(
          16,
          16,
          16,
          24 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          _basicCard(theme),
          _sectionTitle(theme, '绑定工作区', '新话题自动继承'),
          _workspaceCard(theme),
          _sectionTitle(
            theme,
            '工具集',
            '已启用 ${_tools.length}/${AgentToolGroup.values.length}',
          ),
          _toolsCard(theme),
          _sectionTitle(theme, '专长提示词', '可选'),
          ModelSettingsCard(
            padding: const EdgeInsets.all(4),
            child: TextField(
              controller: _prompt,
              minLines: 6,
              maxLines: 14,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontSize: 14,
                height: 1.55,
              ),
              decoration: InputDecoration(
                hintText: '描述智能体的角色、工作方式和输出偏好…',
                hintStyle: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                border: InputBorder.none,
                contentPadding: const EdgeInsets.all(12),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 6, 4, 0),
            child: Text(
              '专长提示词会补充内置指南，不会覆盖它。',
              style: theme.textTheme.bodySmall?.copyWith(
                fontSize: 12,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionTitle(ThemeData theme, String title, String detail) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
      child: Row(
        children: [
          Expanded(child: ModelSectionTitle(title)),
          Text(
            detail,
            style: theme.textTheme.bodySmall?.copyWith(
              fontSize: 12,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _basicCard(ThemeData theme) {
    final cs = theme.colorScheme;
    return ModelSettingsCard(
      padding: const EdgeInsets.all(12),
      child: Row(
        children: [
          Tooltip(
            message: '更换头像',
            child: InkWell(
              onTap: _editEmoji,
              borderRadius: BorderRadius.circular(16),
              child: Ink(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  color: cs.primary.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Center(
                  child: Text(_emoji, style: const TextStyle(fontSize: 28)),
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      '名称',
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: 12,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                    if (widget.profile?.builtin ?? false) ...[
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
                          '内置预设',
                          style: TextStyle(fontSize: 10, color: cs.primary),
                        ),
                      ),
                    ],
                  ],
                ),
                TextField(
                  controller: _name,
                  textInputAction: TextInputAction.done,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                  ),
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: '输入智能体名称',
                    border: InputBorder.none,
                    contentPadding: EdgeInsets.only(top: 4, bottom: 2),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _workspaceCard(ThemeData theme) {
    final cs = theme.colorScheme;
    final workspace = ref
        .watch(recentWorkspacesViewProvider)
        .where((w) => w.id == _workspaceId)
        .firstOrNull;
    final missing = _workspaceId != null && workspace == null;
    final title =
        workspace?.name ??
        (_workspaceId == null ? '不绑定' : (_workspaceName ?? '工作区不可用'));
    final subtitle = workspace != null
        ? (workspace.displayPath ?? workspace.root)
        : missing
        ? '未找到此工作区，请重新选择'
        : '点击选择已有工作区或打开新目录';
    return ModelSettingsCard(
      padding: EdgeInsets.zero,
      child: InkWell(
        onTap: _pickWorkspace,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
          child: Row(
            children: [
              _iconBox(
                missing ? LucideIcons.triangleAlert : LucideIcons.folderTree,
                missing ? cs.error : cs.primary,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: 12,
                        color: missing ? cs.error : cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                LucideIcons.chevronsUpDown,
                size: 16,
                color: cs.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _toolsCard(ThemeData theme) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns =
            constraints.maxWidth >= MediaQuery.textScalerOf(context).scale(300)
            ? 2
            : 1;
        final width = (constraints.maxWidth - (columns - 1) * 8) / columns;
        return Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final group in AgentToolGroup.values)
              SizedBox(width: width, child: _toolTile(theme, group)),
          ],
        );
      },
    );
  }

  Widget _toolTile(ThemeData theme, AgentToolGroup group) {
    final cs = theme.colorScheme;
    final (label, icon) = switch (group) {
      AgentToolGroup.fileEditor => ('文件编辑', LucideIcons.filePen),
      AgentToolGroup.terminal => ('终端', LucideIcons.terminal),
      AgentToolGroup.webSearch => ('网络搜索', LucideIcons.globe),
      AgentToolGroup.knowledgeBase => ('知识库', LucideIcons.library),
      AgentToolGroup.skills => ('技能', LucideIcons.sparkles),
      AgentToolGroup.pptx => ('PPT 生成', LucideIcons.presentation),
    };
    final selected = _tools.contains(group);
    return Semantics(
      checked: selected,
      child: Material(
        color: selected ? cs.primary.withValues(alpha: 0.08) : cs.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(
            color: selected
                ? cs.primary.withValues(alpha: 0.45)
                : theme.dividerColor,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => setState(() {
            if (!_tools.remove(group)) _tools.add(group);
          }),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            child: Row(
              children: [
                Icon(
                  icon,
                  size: 18,
                  color: selected ? cs.primary : cs.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                ),
                Icon(
                  selected ? LucideIcons.circleCheck : LucideIcons.circle,
                  size: 16,
                  color: selected
                      ? cs.primary
                      : cs.onSurfaceVariant.withValues(alpha: 0.4),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _iconBox(IconData icon, Color color) => Container(
    width: 30,
    height: 30,
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(8),
    ),
    child: Icon(icon, size: 16, color: color),
  );
}
