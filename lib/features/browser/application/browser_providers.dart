import 'package:aetherlink_browser/aetherlink_browser.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/features/browser/data/repositories/user_tab_repository_impl.dart';
import 'package:aetherlink_flutter/features/browser/domain/repositories/user_tab_repository.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/browser/browser_tool.dart';

// 浏览器 feature 的组装点：页面只依赖这里暴露的端口，`data` 实现只在此处
// 接入（同 `model_providers.dart` 的写法）。

/// 用户标签持久化。单例：写入队列必须只有一条，否则可能互相覆盖。
final userTabRepositoryProvider = Provider<UserTabRepository>(
  (ref) => UserTabRepositoryImpl(),
);

/// 与智能体浏览器工具共用的会话管理器。页面必须拿到同一个实例，才能实时
/// 渲染智能体正在用的 WebView。
final browserSessionManagerProvider = Provider<BrowserSessionManager>(
  (ref) => sharedBrowserManager(),
);
