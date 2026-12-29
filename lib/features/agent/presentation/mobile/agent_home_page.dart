import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/app/di/model_access.dart';
import 'package:aetherlink_flutter/app/di/model_selector_access.dart';
import 'package:aetherlink_flutter/app/di/sidebar_layout_access.dart';
import 'package:aetherlink_flutter/app/router/app_router.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_providers.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_profile.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_task.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/hooks/agent_hooks_page.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/settings/agent_mcp_page.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/settings/agent_permission_rules_page.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/settings/agent_profile_edit_page.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/settings/agent_skills_page.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/agent_task_shell.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/sidebar/agent_sidebar.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/widgets/agent_input_bar.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/widgets/agent_status.dart';
import 'package:aetherlink_flutter/shared/utils/haptics.dart';
import 'package:aetherlink_flutter/shared/widgets/sidebar_host.dart';

/// 智能体模式主界面壳（/agent）：侧栏宿主 + 当前话题的任务工作台。
/// UI 稿 §二/§四；与聊天主界面通过侧栏底部按钮互切，模式持久化。
class AgentHomePage extends ConsumerWidget {
  const AgentHomePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final profiles = ref.watch(agentProfilesProvider);
    final profileId = ref.watch(selectedAgentProfileIdProvider);
    final profile =
        profiles.where((p) => p.id == profileId).firstOrNull ??
        profiles.firstOrNull;
    final selectedId = ref.watch(selectedAgentTaskIdProvider);
    // 页面骨架只关心选中话题的归属/标题/状态；轮数、token 等高频字段
    // 由状态条自己订阅，避免整页（含事件流 markdown）跟着重建。
    final (
      String? taskProfileId,
      String? title,
      AgentTaskStatus? status,
    ) = selectedId == null
        ? (null, null, null)
        : ref.watch(
            agentTaskProvider(
              selectedId,
            ).select((t) => (t?.profileId, t?.title, t?.status)),
          );
    final taskId = taskProfileId != null && taskProfileId == profile?.id
        ? selectedId
        : null;

    // 顶栏 chrome 与主聊天同款：纸面 surface、无阴影、1px 底分隔线。
    // 顶栏归聊天页所有（随 PageView 整屏横滑，工作台页有自己的精简顶栏，
    // 不再叠两层）；一个智能体都没有时才用 Scaffold.appBar。
    final showShell = profile != null;
    final isStarted = taskId != null && status != AgentTaskStatus.draft;
    final appBar = AppBar(
      backgroundColor: theme.colorScheme.surface,
      foregroundColor: theme.colorScheme.onSurface,
      elevation: 0,
      scrolledUnderElevation: 0,
      shape: Border(bottom: BorderSide(color: theme.dividerColor)),
      titleSpacing: 0,
      leading: Builder(
        builder: (context) {
          final scope = SidebarScope.watch(context, aspect: SidebarAspect.menu);
          final isDocked = scope?.isDocked ?? false;
          final isOpen = scope?.isSidebarOpen ?? false;
          final iconData = isDocked
              ? (isOpen
                    ? LucideIcons.panelLeftClose
                    : LucideIcons.panelLeftOpen)
              : LucideIcons.menu;
          final tooltip = isDocked ? (isOpen ? '收起侧边栏' : '展开侧边栏') : '打开侧边栏';
          return IconButton(
            tooltip: tooltip,
            icon: Icon(iconData, size: 20),
            onPressed: () => SidebarScope.of(context).toggleSidebar(),
          );
        },
      ),
      // 模型选择器放在标题行最右（与话题名持平），状态行单独在下。
      title: taskId == null
          ? Row(
              children: [
                Expanded(
                  child: Text(
                    profile == null
                        ? '智能体'
                        : '${profile.emoji} ${profile.name}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w500,
                      color: theme.colorScheme.onSurface,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                const _TopBarModelSelector(),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        title ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w500,
                          color: theme.colorScheme.onSurface,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    const _TopBarModelSelector(),
                  ],
                ),
                const SizedBox(height: 2),
                AgentStatusLine(taskId: taskId),
              ],
            ),
      // 三点下拉菜单（决策 30）：智能体专属能力入口。当前有
      // 「技能」「MCP」「权限规则」「Hooks」，记忆/工作流后续逐项加入。
      actions: [
        Builder(
          builder: (context) => PopupMenuButton<String>(
            tooltip: '更多',
            icon: const Icon(LucideIcons.ellipsisVertical, size: 20),
            position: PopupMenuPosition.under,
            // 秒开：去掉弹出/收起过渡动画。
            popUpAnimationStyle: AnimationStyle.noAnimation,
            onSelected: (value) {
              if (value == 'skills') showAgentSkillsPage(context);
              if (value == 'mcp') showAgentMcpPage(context);
              if (value == 'permissions') {
                showAgentPermissionRulesPage(context);
              }
              if (value == 'hooks') showAgentHooksPage(context);
              if (value == 'settings') {
                context.push('${AppRouter.settingsPath}?mode=agent');
              }
            },
            itemBuilder: (context) => [
              PopupMenuItem(
                value: 'skills',
                child: Row(
                  children: [
                    Icon(
                      LucideIcons.sparkles,
                      size: 16,
                      color: theme.colorScheme.onSurface.withValues(alpha: 0.7),
                    ),
                    const SizedBox(width: 10),
                    const Text('技能'),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'mcp',
                child: Row(
                  children: [
                    Icon(
                      LucideIcons.plug,
                      size: 16,
                      color: theme.colorScheme.onSurface.withValues(alpha: 0.7),
                    ),
                    const SizedBox(width: 10),
                    const Text('MCP'),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'permissions',
                child: Row(
                  children: [
                    Icon(
                      LucideIcons.shieldCheck,
                      size: 16,
                      color: theme.colorScheme.onSurface.withValues(alpha: 0.7),
                    ),
                    const SizedBox(width: 10),
                    const Text('权限规则'),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'hooks',
                child: Row(
                  children: [
                    Icon(
                      LucideIcons.webhook,
                      size: 16,
                      color: theme.colorScheme.onSurface.withValues(alpha: 0.7),
                    ),
                    const SizedBox(width: 10),
                    const Text('Hooks'),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'settings',
                child: Row(
                  children: [
                    Icon(
                      LucideIcons.settings,
                      size: 16,
                      color: theme.colorScheme.onSurface.withValues(alpha: 0.7),
                    ),
                    const SizedBox(width: 10),
                    const Text('设置'),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
    final sidebarLayout = ref.watch(sidebarLayoutStateProvider);
    return SidebarHost(
      hasScopedDragRegion: showShell,
      width: sidebarLayout.width,
      floatingWidth: sidebarLayout.floatingWidth,
      displayMode: sidebarLayout.displayMode,
      dockedCollapsed: sidebarLayout.collapsedOnWide,
      onDockedCollapsedChanged: (v) => setAppSidebarCollapsedOnWide(ref, v),
      onWidthCommit: (w) => commitAppSidebarWidth(ref, w),
      onOpened: Haptics.instance.onSidebar,
      drawer: const AgentSidebar(),
      child: Scaffold(
        appBar: showShell ? null : appBar,
        body: showShell
            ? AgentTaskShell(
                taskId: taskId,
                topBar: appBar,
                // 空白草稿话题与无话题选中同款空态；草稿把 task 传给输入栏，
                // 第一条消息落在该话题上而不是另建新任务。
                draft: isStarted
                    ? null
                    : _DraftTopicView(profile: profile, taskId: taskId),
              )
            : Center(
                child: Text(
                  '还没有智能体，去侧边栏新建一个',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
                  ),
                ),
              ),
      ),
    );
  }
}

/// 顶栏模型选择器（话题名右侧）：紧凑 chip，实时显示 App 级当前模型，
/// 点击弹模型选择器（智能体引擎每轮现取当前模型）。
class _TopBarModelSelector extends ConsumerWidget {
  const _TopBarModelSelector();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final name = ref.watch(appCurrentModelProvider).value?.model.name ?? '选择模型';
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 132),
      child: Material(
        color: cs.onSurface.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          onTap: () => showAppModelSelectorDialog(context),
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  LucideIcons.brain,
                  size: 13,
                  color: cs.onSurface.withValues(alpha: 0.7),
                ),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: cs.onSurface.withValues(alpha: 0.8),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 干净新话题（草稿态）：像普通聊天一样空白，发第一条消息才开始任务。
/// 工作区继承自当前智能体（已拍板：工作区绑在智能体上，在智能体
/// 设置里改），未绑定时在这里提醒去设置。
class _DraftTopicView extends ConsumerWidget {
  const _DraftTopicView({required this.profile, this.taskId});

  final AgentProfile profile;

  /// 非空 = 已在列表占位的草稿话题；空 = 无话题选中。
  final String? taskId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = taskId;
    final task = id == null ? null : ref.watch(agentTaskProvider(id));
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    // 话题可以单独换过工作区，显示它实际用的那个。
    final workspaceName = task != null && task.workspaceId.isNotEmpty
        ? task.workspaceName
        : profile.workspaceName;
    final bound = workspaceName != null;
    return Column(
      children: [
        Expanded(
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(profile.emoji, style: const TextStyle(fontSize: 40)),
                const SizedBox(height: 12),
                Material(
                  color: cs.onSurface.withValues(alpha: 0.05),
                  borderRadius: BorderRadius.circular(8),
                  child: InkWell(
                    // 点工作区 chip 直达智能体编辑页（绑定/换绑工作区）。
                    onTap: () =>
                        showAgentProfileEditPage(context, profile: profile),
                    borderRadius: BorderRadius.circular(8),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            LucideIcons.folderTree,
                            size: 14,
                            color: cs.onSurface.withValues(alpha: 0.6),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            workspaceName ?? '未绑定工作区 · 点这里去绑定',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: cs.onSurface.withValues(alpha: 0.7),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  bound ? '发送第一条消息开始任务' : '绑定工作区后即可开始任务',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: cs.onSurface.withValues(alpha: 0.5),
                  ),
                ),
              ],
            ),
          ),
        ),
        AgentInputBar(task: task),
      ],
    );
  }
}
