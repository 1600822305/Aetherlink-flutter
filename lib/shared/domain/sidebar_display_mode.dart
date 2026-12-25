/// 聊天和智能体共用的窄屏侧边栏显示方式。
enum SidebarDisplayMode {
  overlay('overlay', '覆盖'),
  push('push', '推开'),
  floating('floating', '悬浮');

  const SidebarDisplayMode(this.id, this.label);

  /// 持久化用的字符串 id（同时也是 json_serializable 默认编码的枚举名）。
  final String id;

  /// 设置项下拉的标签。
  final String label;

  static SidebarDisplayMode fromId(String? id) {
    for (final v in SidebarDisplayMode.values) {
      if (v.id == id) return v;
    }
    return SidebarDisplayMode.overlay;
  }
}
