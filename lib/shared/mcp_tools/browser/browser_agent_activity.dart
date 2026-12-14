import 'package:flutter/foundation.dart';

/// 智能体最近一次浏览器操作（给共驾胶囊显示「点击「xx」· 第 3 步」）。
class BrowserAgentAction {
  const BrowserAgentAction({
    required this.sessionId,
    required this.toolName,
    required this.label,
    required this.step,
    required this.at,
  });

  final String sessionId;
  final String toolName;

  /// 给人看的一句话，不含输入内容（可能是密码）。
  final String label;

  /// 该会话内的第几次操作，从 1 开始。
  final int step;
  final DateTime at;
}

/// 智能体浏览器操作的实时记录：浏览器工具执行时写入，共驾界面读取。
///
/// 放在 shared 而不是浏览器 feature：写方是工具层（智能体与聊天共用），
/// 读方是浏览器界面，两边都只依赖这里。
class BrowserAgentActivity extends ChangeNotifier {
  BrowserAgentActivity();

  static final BrowserAgentActivity instance = BrowserAgentActivity();

  final Map<String, BrowserAgentAction> _bySession = {};
  final Map<String, String> _latestByScope = {};

  BrowserAgentAction? of(String sessionId) => _bySession[sessionId];

  /// 某个对话作用域里智能体最近动过的会话（旁观时据此跟着它切标签）。
  String? latestSessionIn(String scope) => _latestByScope[scope];

  void record(String sessionId, String toolName, Map<String, Object?> args) {
    final step = (_bySession[sessionId]?.step ?? 0) + 1;
    _bySession[sessionId] = BrowserAgentAction(
      sessionId: sessionId,
      toolName: toolName,
      label: describeBrowserAction(toolName, args),
      step: step,
      at: DateTime.now(),
    );
    final scope = browserSessionScope(sessionId);
    if (scope != null) _latestByScope[scope] = sessionId;
    notifyListeners();
  }

  void forget(String sessionId) {
    if (_bySession.remove(sessionId) == null) return;
    _latestByScope.removeWhere((_, id) => id == sessionId);
    notifyListeners();
  }
}

/// 会话 id 的对话作用域部分（`<作用域>::<会话>`），没有作用域时为 null。
String? browserSessionScope(String sessionId) {
  final i = sessionId.indexOf('::');
  return i <= 0 ? null : sessionId.substring(0, i);
}

/// 把一次工具调用描述成一句话。故意不展示 `browser_input` 的文本和
/// `browser_run` 的脚本：前者可能是密码，后者对用户没有意义。
String describeBrowserAction(String toolName, Map<String, Object?> args) {
  String? text(String key) {
    final v = args[key];
    if (v is! String) return null;
    final t = v.trim();
    return t.isEmpty ? null : t;
  }

  final target = _targetLabel(text('target'));
  return switch (toolName) {
    'browser_open' => '打开 ${_hostOf(text('url')) ?? '网页'}',
    'browser_read' => '读取页面内容',
    'browser_snapshot_dom' => '查看页面结构',
    'browser_snapshot' => '截图查看页面',
    'browser_click' => '点击${target ?? '页面'}',
    'browser_input' => '在${target ?? '输入框'}中输入文字',
    'browser_select' => '选择「${_clip(text('value') ?? '选项')}」',
    'browser_press' => '按下 ${text('key') ?? '按键'}',
    'browser_scroll' => text('direction') == 'up' ? '向上滚动' : '向下滚动',
    'browser_wait' => '等待页面加载',
    'browser_run' => '执行页面脚本',
    'browser_hand_off' => '请你接手处理',
    'browser_take_over' => '确认收回控制权',
    _ => '操作页面',
  };
}

/// `role:button:登录` → 「登录」；`@3` → 元素 @3；CSS 原样不展示。
String? _targetLabel(String? target) {
  if (target == null) return null;
  if (target.startsWith('role:')) {
    final parts = target.split(':');
    final name = parts.length >= 3 ? parts.sublist(2).join(':').trim() : '';
    return name.isEmpty ? null : '「${_clip(name)}」';
  }
  if (RegExp(r'^@\d+$').hasMatch(target)) return '元素 $target';
  return null;
}

String? _hostOf(String? url) {
  if (url == null) return null;
  final host = Uri.tryParse(url.contains('://') ? url : 'https://$url')?.host;
  if (host == null || host.isEmpty) return null;
  return host.startsWith('www.') ? host.substring(4) : host;
}

String _clip(String s) => s.length <= 16 ? s : '${s.substring(0, 15)}…';
