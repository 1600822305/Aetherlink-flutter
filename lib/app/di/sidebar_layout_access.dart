/// App-level composition seam：跨主界面（聊天 / 智能体）共享侧边栏布局偏好
/// （宽度、窄屏显示模式、宽屏折叠状态），避免 feature 之间直接互相依赖
/// （见 test/architecture/import_boundaries_test.dart）。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/features/chat/application/sidebar/sidebar_settings_controller.dart';
import 'package:aetherlink_flutter/shared/domain/sidebar_display_mode.dart';

/// 侧边栏布局状态只读快照（与具体 feature 实体解耦）。
class SidebarLayoutState {
  const SidebarLayoutState({
    required this.width,
    required this.displayMode,
    required this.floatingWidth,
    required this.collapsedOnWide,
  });

  final double width;
  final SidebarDisplayMode displayMode;
  final double? floatingWidth;
  final bool collapsedOnWide;

  @override
  bool operator ==(Object other) =>
      other is SidebarLayoutState &&
      other.width == width &&
      other.floatingWidth == floatingWidth &&
      other.displayMode == displayMode &&
      other.collapsedOnWide == collapsedOnWide;

  @override
  int get hashCode =>
      Object.hash(width, floatingWidth, displayMode, collapsedOnWide);
}

/// 跨主界面监听当前侧边栏布局设置（宽度、窄屏显示方式、宽屏折叠状态）。
final sidebarLayoutStateProvider = Provider<SidebarLayoutState>((ref) {
  final settings = ref.watch(sidebarSettingsControllerProvider);
  return SidebarLayoutState(
    width: settings.sidebarWidth,
    displayMode: settings.sidebarDisplayMode,
    floatingWidth: settings.floatingSidebarWidth,
    collapsedOnWide: settings.sidebarCollapsedOnWide,
  );
});

/// 实时预览侧边栏宽度（拖拽分隔条期间不写盘）。
void previewAppSidebarWidth(WidgetRef ref, double width) => ref
    .read(sidebarSettingsControllerProvider.notifier)
    .previewSidebarWidth(width);

/// 持久化提交侧边栏宽度。
void commitAppSidebarWidth(WidgetRef ref, double width) =>
    ref.read(sidebarSettingsControllerProvider.notifier).setSidebarWidth(width);

/// 持久化宽屏（平板/桌面）侧边栏折叠状态。
void setAppSidebarCollapsedOnWide(WidgetRef ref, bool collapsed) => ref
    .read(sidebarSettingsControllerProvider.notifier)
    .setSidebarCollapsedOnWide(collapsed);
