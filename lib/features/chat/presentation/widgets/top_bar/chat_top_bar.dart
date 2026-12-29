import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/app/di/model_access.dart';
import 'package:aetherlink_flutter/app/di/top_toolbar_access.dart';
import 'package:aetherlink_flutter/app/di/model_combo_access.dart';
import 'package:aetherlink_flutter/app/router/app_router.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_providers.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_controller.dart';
import 'package:aetherlink_flutter/features/chat/application/sidebar_controllers.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/chat_search/chat_search_dialog.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/sheets/branch_manager_sheet.dart';
import 'package:aetherlink_flutter/features/models/domain/current_model.dart';
import 'package:aetherlink_flutter/shared/domain/top_toolbar_settings.dart';
import 'package:aetherlink_flutter/shared/widgets/sidebar_host.dart';
import 'package:aetherlink_flutter/shared/widgets/top_toolbar_component_catalog.dart';

import 'package:aetherlink_flutter/features/chat/presentation/widgets/top_bar/toolbar_actions.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/top_bar/toolbar_buttons.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/top_bar/toolbar_group.dart';

/// Static UI strings, ported verbatim from the original (i18n is a later
/// effort, per the M4.1 approach).
const String _menuTooltip = '打开侧边栏';
const String _settingsTooltip = '设置';
const String _newTopicTooltip = '新建话题';
const String _searchTooltip = '搜索';
const String _condenseTooltip = '压缩上下文';
const String _miniMapTooltip = '迷你地图';
const String _branchManagerTooltip = '分支管理';

/// The chat top bar, driven by the appearance 顶部工具栏 DIY 设置 page's
/// [TopToolbarSettings] (read through the [appTopToolbarSettings] composition
/// seam — never `settings/application` directly, per import-boundary Rule 3).
///
/// Mirrors the original `ChatPageUI` toolbar:
/// - When `positions` is non-empty (`isDIYLayout`) the placed components are
///   rendered at their free `x%/y%` inside the toolbar (`translate(-50%,-50%)`),
///   exactly like the settings preview consumes the same config.
/// - Otherwise the original default layout shows: left = menu (drawer trigger) +
///   topic name, right = model selector + settings.
///
/// The model selector honors `modelSelectorDisplayStyle` (icon ⇒ a `Bot`
/// `IconButton`; text ⇒ the outlined model-name/provider stack of the original
/// `UnifiedModelDisplay`). Glyphs are the 1:1 catalog glyphs (lucide + the
/// non-lucide SVGs), never Material substitutes.
///
/// Wired actions: menu opens the drawer, settings pushes `/settings`, the model
/// selector opens the picker (or jumps to model settings when none exist), 新建话题
/// creates a fresh topic for the current assistant ([Topics.create]) and 清空内容
/// clears the current topic's messages ([Topics.clearMessages]) behind a
/// two-click confirm (port of the original `handleClearTopicWithConfirm`), and
/// 搜索 opens the 聊天搜索 modal (port of `ChatSearchInterface`). 压缩上下文 is a
/// full-fidelity glyph whose behavior is a later slice, so it renders disabled
/// rather than as a fake button. The selector shows the current model's name
/// once configured,
/// otherwise the "未配置模型" placeholder — never a fabricated model name.
class ChatTopBar extends ConsumerWidget implements PreferredSizeWidget {
  const ChatTopBar({super.key});

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final settings = ref.watch(appTopToolbarSettingsProvider);
    final topic = ref.watch(currentTopicProvider).value;
    final current = ref.watch(appCurrentModelProvider).value;
    final providers = ref.watch(appModelProvidersProvider).value ?? const [];
    final hasModels = providers.any((p) => p.models.isNotEmpty);
    final comboState = ref.watch(modelComboControllerProvider);
    final activeComboId = comboState.selectedComboId;
    final comboName = activeComboId != null
        ? comboState.combos
              .where((c) => c.id == activeComboId)
              .firstOrNull
              ?.name
        : null;

    // The original header is light and flat: `bg-paper` fill, `elevation 0` and
    // a 1px bottom divider (`baseStyles.appBar`). All colors are theme tokens.
    final isDiy = settings.positions.isNotEmpty || settings.groups.isNotEmpty;

    if (isDiy) {
      return AppBar(
        backgroundColor: theme.colorScheme.surface,
        foregroundColor: theme.colorScheme.onSurface,
        elevation: 0,
        scrolledUnderElevation: 0,
        shape: Border(bottom: BorderSide(color: theme.dividerColor)),
        automaticallyImplyLeading: false,
        titleSpacing: 0,
        title: SizedBox(
          height: kToolbarHeight,
          width: double.infinity,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final w = constraints.maxWidth;
              final h = constraints.maxHeight;
              return Stack(
                clipBehavior: Clip.none,
                children: [
                  for (final pos in settings.positions)
                    if (_buildComponent(
                          pos.component,
                          context: context,
                          ref: ref,
                          theme: theme,
                          settings: settings,
                          topicName: topic?.name,
                          current: current,
                          hasModels: hasModels,
                          comboName: comboName,
                        )
                        case final Widget child)
                      Positioned(
                        left: pos.x / 100 * w,
                        top: pos.y / 100 * h,
                        child: FractionalTranslation(
                          translation: const Offset(-0.5, -0.5),
                          child: child,
                        ),
                      ),
                  for (final group in settings.groups)
                    Positioned(
                      left: group.x / 100 * w,
                      top: group.y / 100 * h,
                      child: FractionalTranslation(
                        translation: const Offset(-0.5, -0.5),
                        child: GroupButton(group: group),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      );
    }

    // Default (non-DIY) layout: menu + topic name on the left, model selector +
    // settings on the right (`DEFAULT_TOP_TOOLBAR_SETTINGS`).
    final modelSelector = _buildComponent(
      TopToolbarComponent.modelSelector,
      context: context,
      ref: ref,
      theme: theme,
      settings: settings,
      topicName: topic?.name,
      current: current,
      hasModels: hasModels,
      comboName: comboName,
    );
    return AppBar(
      backgroundColor: theme.colorScheme.surface,
      foregroundColor: theme.colorScheme.onSurface,
      elevation: 0,
      scrolledUnderElevation: 0,
      shape: Border(bottom: BorderSide(color: theme.dividerColor)),
      titleSpacing: 0,
      leading: _buildComponent(
        TopToolbarComponent.menuButton,
        context: context,
        ref: ref,
        theme: theme,
        settings: settings,
        topicName: topic?.name,
        current: current,
        hasModels: hasModels,
      ),
      title: topic == null
          ? const SizedBox.shrink()
          : _TopicTitle(name: topic.name),
      actions: [
        if (topic != null)
          _buildComponent(
            TopToolbarComponent.branchManagerButton,
            context: context,
            ref: ref,
            theme: theme,
            settings: settings,
            topicName: topic.name,
            current: current,
            hasModels: hasModels,
          )!,
        _buildComponent(
          TopToolbarComponent.miniMapButton,
          context: context,
          ref: ref,
          theme: theme,
          settings: settings,
          topicName: topic?.name,
          current: current,
          hasModels: hasModels,
        )!,
        if (modelSelector != null) modelSelector,
        _buildComponent(
          TopToolbarComponent.settingsButton,
          context: context,
          ref: ref,
          theme: theme,
          settings: settings,
          topicName: topic?.name,
          current: current,
          hasModels: hasModels,
        )!,
        const SizedBox(width: 4),
      ],
    );
  }

  /// Builds a single toolbar component, or `null` when it should not render
  /// (the original's `renderToolbarComponent` returns `null` for `topicName` /
  /// `clearButton` with no current topic).
  Widget? _buildComponent(
    TopToolbarComponent component, {
    required BuildContext context,
    required WidgetRef ref,
    required ThemeData theme,
    required TopToolbarSettings settings,
    required String? topicName,
    required CurrentModel? current,
    required bool hasModels,
    String? comboName,
  }) {
    switch (component) {
      case TopToolbarComponent.menuButton:
        return Builder(
          builder: (context) {
            final scope = SidebarScope.watch(
              context,
              aspect: SidebarAspect.menu,
            );
            final isDocked = scope?.isDocked ?? false;
            final isOpen = scope?.isSidebarOpen ?? false;
            final icon = isDocked
                ? Icon(
                    isOpen
                        ? LucideIcons.panelLeftClose
                        : LucideIcons.panelLeftOpen,
                    size: 20,
                    color: theme.colorScheme.onSurface,
                  )
                : topToolbarComponentIcon(
                    component,
                    color: theme.colorScheme.onSurface,
                  );
            final tooltip = isDocked
                ? (isOpen ? '收起侧边栏' : '展开侧边栏')
                : _menuTooltip;
            return ToolbarIconButton(
              icon: icon,
              tooltip: tooltip,
              onPressed: () => SidebarScope.of(context).toggleSidebar(),
            );
          },
        );
      case TopToolbarComponent.topicName:
        if (topicName == null) return null;
        return _TopicTitle(name: topicName);
      case TopToolbarComponent.newTopicButton:
        final assistantId = ref.watch(currentAssistantProvider)?.id;
        final hasMessages = ref.watch(
          chatControllerProvider.select(
            (a) => a.value?.messages.isNotEmpty ?? false,
          ),
        );
        final iconColor = assistantId == null
            ? theme.disabledColor
            : theme.colorScheme.onSurface;
        return ToolbarIconButton(
          icon: Icon(
            hasMessages
                ? LucideIcons.messageSquarePlus
                : LucideIcons.messageSquare,
            size: 20,
            color: iconColor,
          ),
          tooltip: _newTopicTooltip,
          onPressed: assistantId == null
              ? null
              : () => ref.read(topicsProvider.notifier).create(assistantId),
        );
      case TopToolbarComponent.clearButton:
        if (topicName == null) return null;
        return const ClearTopicButton();
      case TopToolbarComponent.searchButton:
        return ToolbarIconButton(
          icon: topToolbarComponentIcon(
            component,
            color: theme.colorScheme.onSurface,
          ),
          tooltip: _searchTooltip,
          onPressed: () => showChatSearchDialog(context),
        );
      case TopToolbarComponent.modelSelector:
        return ModelSelector(
          style: settings.modelSelectorDisplayStyle,
          current: current,
          comboName: comboName,
          onPressed: () => openChatModelSelector(context, ref),
        );
      case TopToolbarComponent.settingsButton:
        return ToolbarIconButton(
          icon: topToolbarComponentIcon(
            component,
            color: theme.colorScheme.onSurface,
          ),
          tooltip: _settingsTooltip,
          onPressed: () => context.push(AppRouter.settingsPath),
        );
      case TopToolbarComponent.condenseButton:
        final isStreaming = ref.watch(
          chatControllerProvider.select((a) => a.value?.isStreaming ?? false),
        );
        return ToolbarIconButton(
          icon: topToolbarComponentIcon(
            component,
            color: isStreaming
                ? theme.disabledColor
                : theme.colorScheme.onSurface,
          ),
          tooltip: _condenseTooltip,
          onPressed: isStreaming ? null : () => openCondenseDialog(context),
        );
      case TopToolbarComponent.miniMapButton:
        return ToolbarIconButton(
          icon: topToolbarComponentIcon(
            component,
            color: theme.colorScheme.onSurface,
          ),
          tooltip: _miniMapTooltip,
          onPressed: () => openMiniMap(context, ref),
        );
      case TopToolbarComponent.branchManagerButton:
        return ToolbarIconButton(
          icon: topToolbarComponentIcon(
            component,
            color: theme.colorScheme.onSurface,
          ),
          tooltip: _branchManagerTooltip,
          onPressed: () => showBranchManagerSheet(context),
        );
    }
  }
}

/// The topic name (`Typography variant="h6" noWrap`, 18px/500), ellipsized and
/// width-capped so it stays on one line in either layout.
class _TopicTitle extends StatelessWidget {
  const _TopicTitle({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 200),
      child: Text(
        name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w500,
          color: theme.colorScheme.onSurface,
        ),
      ),
    );
  }
}
