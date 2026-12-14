import 'package:aetherlink_browser/aetherlink_browser.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/shared/mcp_tools/browser/browser_agent_activity.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/browser/browser_tool.dart';

/// 不建 WebView：工具会在派发时失败，但"先记再跑"的记录已经发生。
BrowserSessionManager _manager() => BrowserSessionManager(
  factory: () => throw StateError('tests must not open a WebView'),
);

void main() {
  group('describeBrowserAction', () {
    test('names the element by role name, else by @N', () {
      expect(
        describeBrowserAction('browser_click', {
          'target': 'role:link:Changelog',
        }),
        '点击「Changelog」',
      );
      expect(
        describeBrowserAction('browser_click', {'target': '@7'}),
        '点击元素 @7',
      );
      expect(
        describeBrowserAction('browser_click', {'target': 'div.x > a'}),
        '点击页面',
      );
    });

    test('never shows typed text or scripts', () {
      final input = describeBrowserAction('browser_input', {
        'target': 'role:textbox:密码',
        'text': 'hunter2',
      });
      expect(input, '在「密码」中输入文字');
      expect(input, isNot(contains('hunter2')));
      expect(
        describeBrowserAction('browser_run', {'script': 'alert(1)'}),
        '执行页面脚本',
      );
    });

    test('open shows the host without www', () {
      expect(
        describeBrowserAction('browser_open', {'url': 'https://www.pub.dev/x'}),
        '打开 pub.dev',
      );
      expect(
        describeBrowserAction('browser_open', {'url': 'docs.flutter.dev'}),
        '打开 docs.flutter.dev',
      );
    });
  });

  test('steps count per session and the latest session per scope', () {
    final a = BrowserAgentActivity();
    a.record('task-1::main', 'browser_open', {'url': 'https://a.dev'});
    a.record('task-1::main', 'browser_click', {'target': '@1'});
    a.record('task-1::tab1', 'browser_read', {});
    expect(a.of('task-1::main')!.step, 2);
    expect(a.of('task-1::tab1')!.step, 1);
    expect(a.latestSessionIn('task-1'), 'task-1::tab1');
    expect(a.latestSessionIn('task-2'), isNull);

    a.forget('task-1::tab1');
    expect(a.of('task-1::tab1'), isNull);
    expect(a.latestSessionIn('task-1'), isNull);
  });

  test('browserSessionScope', () {
    expect(browserSessionScope('task-1::main'), 'task-1');
    expect(browserSessionScope('main'), isNull);
    expect(browserSessionScope('::main'), isNull);
  });

  group('runBrowserTool records agent actions', () {
    test('records under the scoped session before running', () async {
      final activity = BrowserAgentActivity();
      await runBrowserTool(
        'browser_click',
        {'target': 'role:button:登录'},
        manager: _manager(),
        scope: 'task-1',
        activity: activity,
      );
      expect(activity.of('task-1::main')!.label, '点击「登录」');
    });

    test('does not record while the user is driving', () async {
      final manager = _manager()
        ..restoreUserSession('task-1::main', 'https://a.dev/');
      final activity = BrowserAgentActivity();
      await runBrowserTool(
        'browser_read',
        const {},
        manager: manager,
        scope: 'task-1',
        activity: activity,
      );
      expect(activity.of('task-1::main'), isNull);
    });
  });
}
