/// App-level composition seam：跨主界面（聊天 / 智能体）共享侧边栏布局偏好
/// （宽度、窄屏推开模式、宽屏折叠状态），避免 feature 之间直接互相依赖
/// （见 test/architecture/import_boundaries_test.dart）。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/features/chat/application/sidebar/sidebar_settings_controller.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/sidebar_settings.dart';

/// 侧边栏布局状态只读快照（与具体 feature 实体解耦）。
class SidebarLayoutState {
  const SidebarLayoutState({
    required this.width,
    required this.pushContent,
    required this.collapsedOnWide,
  });

  final double width;
  final bool pushContent;
  final bool collapsedOnWide;

  @override
  bool operator ==(Object other) =>
      other is SidebarLayoutState &&
      other.width == width &&
      other.pushContent == pushContent &&
      other.collapsedOnWide == collapsedOnWide;

  @override
  int get hashCode => Object.hash(width, pushContent, collapsedOnWide);
}

/// 跨主界面监听当前侧边栏布局设置（宽度、窄屏推开方式、宽屏折叠状态）。
final sidebarLayoutStateProvider = Provider<SidebarLayoutState>((ref) {
  final settings = ref.watch(sidebarSettingsControllerProvider);
  return SidebarLayoutState(
    width: settings.sidebarWidth,
    pushContent: settings.sidebarDisplayMode == SidebarDisplayMode.push,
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
