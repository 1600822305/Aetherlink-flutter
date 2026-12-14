import 'package:aetherlink_browser/aetherlink_browser.dart';

/// 用户自己开的标签的 id 前缀。智能体标签用对话作用域 id（见 `browser_tool.dart`），
/// 两者放在不同作用域，智能体看不到也动不了用户标签。
const String kUserTabPrefix = 'user::';

bool isUserTabId(String id) => id.startsWith(kUserTabPrefix);

/// 多窗口里的一个标签：会话条目，或尚未打开页面的新标签（[info] 为 null）。
class BrowserTab {
  const BrowserTab(this.id, this.info);

  final String id;
  final BrowserSessionInfo? info;

  bool get isUserTab => isUserTabId(id);
  bool get isOpened => info != null;
}

/// 当前帧要展示的标签及其上下文，由 `BrowserTabsController.resolve` 产出。
class BrowserView {
  const BrowserView({
    required this.id,
    required this.info,
    required this.session,
    required this.tabs,
    required this.isHome,
    this.isFresh = false,
    this.needsReopen = false,
  });

  final String id;
  final BrowserSessionInfo? info;

  /// 可直接渲染的会话（已就绪且未崩溃）；首页、未加载、已释放时为 null。
  final HeadlessBrowserSession? session;
  final List<BrowserTab> tabs;
  final bool isHome;

  /// 与上一帧展示的标签或会话不同：地址栏、前进后退、收起状态都要重置。
  final bool isFresh;

  /// 恢复出来的用户标签首次被选中，需要真正加载页面。
  final bool needsReopen;

  bool get isUserTab => isUserTabId(id);
  bool get isWatching => info?.ownership == SessionOwnership.agent;
  bool get hasPersonalTabs => tabs.any((t) => t.isOpened && t.isUserTab);

  /// 用户自己的标签（含尚未加载的新标签）。
  List<BrowserTab> get userTabs => [
    for (final t in tabs)
      if (t.isUserTab) t,
  ];

  /// 智能体开的标签。
  List<BrowserTab> get agentTabs => [
    for (final t in tabs)
      if (!t.isUserTab && t.isOpened) t,
  ];

  /// 有智能体正在主导的标签：标签数角标上亮橙点。
  bool get hasActiveAgent =>
      agentTabs.any((t) => t.info!.ownership == SessionOwnership.agent);
}
