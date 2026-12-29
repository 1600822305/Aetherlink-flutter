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

  test('直接与桥接的管理操作按目标、动作和具体变更隔离，不把凭据带入授权键', () {
    const route = SettingsToolRoute(kMcpManageToolName);
    String direct(Map<String, Object?> args) =>
        approvalGraceKey(route, kMcpManageToolName, args);
    String bridge(Map<String, Object?> args) =>
        approvalGraceKey(const BridgeToolRoute(), 'mcp_bridge', {
          'action': 'call',
          'server': '@aether/settings',
          'tool': 'manage_mcp',
          'arguments': args,
        });
    const remove = {'action': 'remove', 'id': 'a'};
    const enable = {'action': 'toggle', 'id': 'a', 'enabled': true};
    const update = {
      'action': 'update',
      'id': 'a',
      'config': {
        'headers': {'X-Custom': 'opaque-secret'},
      },
    };
    expect(direct(remove), bridge(remove));
    expect(direct(remove), isNot(direct({...remove, 'id': 'b'})));
    expect(bridge(remove), isNot(bridge({...remove, 'id': 'b'})));
    expect(bridge(remove), isNot(bridge(enable)));
    expect(bridge(enable), isNot(direct({...enable, 'enabled': false})));
    expect(bridge(update), isNot(contains('opaque-secret')));
    expect(bridge(update), isNot(bridge({...update, 'workspace': 'remote'})));
    expect(
      bridge(update),
      isNot(
        bridge({
          ...update,
          'config': {'timeout': 90},
        }),
      ),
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
