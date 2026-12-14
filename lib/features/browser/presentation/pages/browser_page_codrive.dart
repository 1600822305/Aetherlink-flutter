import 'dart:async';

import 'package:aetherlink_browser/aetherlink_browser.dart';
import 'package:flutter/material.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_controller.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/browser/browser_agent_activity.dart';
import 'package:aetherlink_flutter/shared/widgets/app_toast.dart';

/// 浏览器页的共驾行为：接管 / 交回 / 回到对话，以及旁观时跟着智能体切标签。
/// 从页面拆出来控制页面体量；各方法实现 `BrowserChrome` 里对应的成员。
mixin BrowserPageCoDrive<T extends StatefulWidget> on State<T> {
  BrowserController get browser;
  bool get isShowingTabs;
  void exit();

  void claim(String id) => browser.manager.userClaim(id);

  void handBack(String id) {
    browser.manager.takeOver(id);
    AppToast.info(
      context,
      '已交回，智能体会接着做',
      duration: const Duration(seconds: 4),
      action: AppToastAction(
        label: '回到对话',
        onPressed: () {
          if (mounted) backToChat();
        },
      ),
    );
  }

  void backToChat() => exit();

  void startFollowingAgent() {
    BrowserAgentActivity.instance.addListener(_followAgent);
    browser.manager.addListener(_followAgent);
  }

  void stopFollowingAgent() {
    BrowserAgentActivity.instance.removeListener(_followAgent);
    browser.manager.removeListener(_followAgent);
  }

  /// 正在旁观某个智能体标签时：它请你接手的标签优先，其次它最近动过的
  /// 标签——切过去，不用自己去多窗口里找。用户接管后（不再是旁观）不跟。
  void _followAgent() {
    // 通知可能来自工具执行中途，放到微任务里再改选中，避免撞上构建期。
    scheduleMicrotask(() {
      if (!mounted || isShowingTabs) return;
      final tabs = browser.tabs;
      final id = tabs.currentId;
      if (id == null || !tabs.isWatching(id)) return;
      final scope = browserSessionScope(id);
      if (scope == null) return;
      final infos = browser.manager.sessionInfos;
      final delegated = infos
          .where(
            (i) =>
                i.ownership == SessionOwnership.delegatedToUser &&
                browserSessionScope(i.id) == scope,
          )
          .firstOrNull;
      final target =
          delegated?.id ?? BrowserAgentActivity.instance.latestSessionIn(scope);
      if (target == null || target == id) return;
      if (!infos.any((i) => i.id == target)) return;
      tabs.select(target);
    });
  }
}
