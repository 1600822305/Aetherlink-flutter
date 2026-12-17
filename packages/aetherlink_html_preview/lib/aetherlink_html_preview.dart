/// 聊天里 AI 生成 HTML 的沙箱预览。
///
/// 与 `aetherlink_browser` 刻意分开：那边是「浏览真实网页」（多窗口、持久
/// profile、登录态），这里跑的是不可信的模型输出，配置必须锁死且互不共享。
library;

export 'src/console_log.dart';
export 'src/html_document.dart';
export 'src/html_snapshot.dart';
export 'src/navigation_policy.dart';
export 'src/platform_support.dart';
export 'src/sandboxed_html_view.dart';
