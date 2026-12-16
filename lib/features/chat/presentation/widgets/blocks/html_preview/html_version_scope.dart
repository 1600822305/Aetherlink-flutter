import 'package:flutter/widgets.dart';

import 'html_versions.dart';

/// 让消息里的 HTML 代码块拿到「同一对话里的其它 HTML」，用来做版本切换。
///
/// 由聊天消息列表提供；笔记、智能体工作台等别处没有这个作用域，预览页就
/// 只显示当前这一份。[load] 在点开预览时才调用，不随流式输出反复计算。
class HtmlVersionScope extends InheritedWidget {
  const HtmlVersionScope({required this.load, required super.child, super.key});

  final List<HtmlVersion> Function() load;

  static HtmlVersionScope? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<HtmlVersionScope>();

  @override
  bool updateShouldNotify(HtmlVersionScope oldWidget) => false;
}
