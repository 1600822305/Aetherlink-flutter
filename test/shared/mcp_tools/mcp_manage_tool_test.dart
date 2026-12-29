import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/shared/config/builtin_skills.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/mcp_manage_request.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/mcp_manage_tool.dart';

void main() {
  test('内置技能「MCP 服务器管理」存在且正文完整', () {
    final skill = kBuiltinSkills
        .where((s) => s.id == 'builtin-mcp-manage')
        .single;
    expect(skill.name, 'MCP 服务器管理');
    expect(skill.enabled, isTrue);
    expect(skill.version, '2.0.0');
    expect(McpManageActions.all.toSet(), hasLength(15));
    for (final action in McpManageActions.all) {
      expect(skill.content, contains('`$action`'));
    }
    for (final keyword in [
      'possibleDuplicateIds',
      'COMMAND_NOT_FOUND',
      'AUTH_FAILED',
      'DISCOVERY_FAILED',
      'load_mcp_tools',
      'current_profile',
      'CONFIG_CONFLICT',
      'PERMISSION_DENIED',
      'credentialsDropped',
      'exposedNames',
    ]) {
      expect(skill.content, contains(keyword));
    }
    expect(skill.content, contains('manage_mcp'));
    expect(skill.content, contains('stdio'));
    expect(skill.content, contains('mcpServers 条目'));
    expect(skill.content, contains('workspaces'));
    expect(skill.content, contains('内置工具（@aether/…）不在本工具管辖范围'));
    expect(skill.content, contains('validate'));
    expect(skill.content, contains('update'));
    expect(skill.content, contains('errorInfo'));
  });

  test('manage_mcp 工具定义指向技能，schema 覆盖全部 action', () {
    expect(kMcpManageToolDefinition.name, kMcpManageToolName);
    // Anthropic 把 `mcp_` 单下划线前缀判定为伪装 Claude Code，OAuth 通道 400。
    expect(kMcpManageToolName.startsWith('mcp_'), isFalse);
    expect(kMcpManageToolDefinition.description, contains('MCP 服务器管理'));
    final props =
        kMcpManageToolDefinition.inputSchema['properties']
            as Map<String, Object?>;
    final action = props['action'] as Map<String, Object?>;
    expect(action['enum'], McpManageActions.all);
    expect(props.containsKey('workspace'), isTrue);
    expect(props.containsKey('id'), isTrue);
  });

  test('审批分级：只读操作免审，写操作需确认', () {
    for (final action in McpManageActions.readOnly) {
      expect(mcpManageNeedsConfirmation({'action': action}), isFalse);
    }
    expect(
      mcpManageNeedsConfirmation({'action': 'tools', 'refresh': true}),
      isTrue,
    );
    for (final action in McpManageActions.all.where(
      (a) => !McpManageActions.readOnly.contains(a),
    )) {
      expect(mcpManageNeedsConfirmation({'action': action}), isTrue);
    }
    expect(mcpManageNeedsConfirmation({}), isTrue);
    expect(mcpManageNeedsConfirmation({'action': 'unknown'}), isTrue);
  });

  test('审批摘要按 action 生成', () {
    expect(
      mcpManageConfirmSummary({'action': 'add', 'name': 'fs'}),
      contains('添加 MCP 服务器「fs」'),
    );
    expect(
      mcpManageConfirmSummary({'action': 'remove', 'id': 'mcp_1'}),
      contains('删除 MCP 服务器「mcp_1」'),
    );
    expect(
      mcpManageConfirmSummary({
        'action': 'toggle',
        'name': 'fs',
        'enabled': false,
      }),
      contains('停用 MCP 服务器「fs」'),
    );
    expect(
      mcpManageConfirmSummary({'action': 'update', 'id': 'mcp_1'}),
      contains('修改 MCP 服务器「mcp_1」'),
    );
  });

  test('审批摘要不回显凭据值，只显示键名与脱敏目标', () {
    final summary = mcpManageConfirmSummary({
      'action': 'add',
      'name': 'github',
      'config': {
        'type': 'streamableHttp',
        'url': 'https://user:secret@example.com/mcp?token=abcdef',
        'headers': {'Authorization': 'Bearer super-secret'},
        'command': 'npx',
        'args': ['-y', '--token=cli-secret'],
        'env': {'GITHUB_TOKEN': 'env-secret'},
      },
    });
    expect(summary, contains('添加 MCP 服务器「github」'));
    expect(summary, contains('GITHUB_TOKEN'));
    expect(summary, contains('Authorization'));
    expect(summary, isNot(contains('super-secret')));
    expect(summary, isNot(contains('env-secret')));
    expect(summary, isNot(contains('cli-secret')));
    expect(summary, isNot(contains('abcdef')));
  });
}
