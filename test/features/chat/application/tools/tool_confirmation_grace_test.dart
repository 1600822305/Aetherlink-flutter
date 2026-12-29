import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/chat/application/tools/tool_confirmation.dart';
import 'package:aetherlink_flutter/features/chat/application/tools/tool_routes.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/mcp_manage_tool.dart';

void main() {
  test('Bridge 免确认按内层服务器与工具隔离', () {
    const route = BridgeToolRoute();
    final create = approvalGraceKey(route, 'mcp_bridge', {
      'action': 'call',
      'server': 'github',
      'tool': 'create_issue',
    });
    final remove = approvalGraceKey(route, 'mcp_bridge', {
      'action': 'call',
      'server': 'github',
      'tool': 'delete_repo',
    });
    final other = approvalGraceKey(route, 'mcp_bridge', {
      'action': 'call',
      'server': 'gitlab',
      'tool': 'create_issue',
    });
    expect(create, 'mcp_bridge::github::create_issue');
    expect(remove, isNot(equals(create)));
    expect(other, isNot(equals(create)));
    expect(
      approvalGraceKey(route, 'mcp_bridge', {
        'action': 'list_tools',
        'server': 'github',
      }),
      'mcp_bridge::list_tools',
    );
  });

  test('manage_mcp 免确认按 action 隔离', () {
    const route = SettingsToolRoute(kMcpManageToolName);
    expect(
      approvalGraceKey(route, kMcpManageToolName, {'action': 'add'}),
      'manage_mcp::add',
    );
    expect(
      approvalGraceKey(route, kMcpManageToolName, {'action': 'remove'}),
      'manage_mcp::remove',
    );
  });

  test('普通工具按工具名', () {
    expect(
      approvalGraceKey(
        const TerminalToolRoute('terminal_execute'),
        'terminal_execute',
        const {},
      ),
      'terminal_execute',
    );
  });
}
