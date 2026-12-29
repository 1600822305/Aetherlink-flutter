import 'package:aetherlink_flutter/app/di/mcp_servers_access.dart';
import 'package:aetherlink_flutter/app/di/skills_access.dart';
import 'package:aetherlink_flutter/features/workspace/application/workspace_store.dart';
import 'package:aetherlink_flutter/features/workspace/domain/workspace.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';
import 'package:aetherlink_flutter/shared/domain/skill.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/mcp_manage_request.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/mcp_manage_tool.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/skill_manage_tool.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _BrokenServers extends McpServers {
  @override
  Future<List<McpServer>> build() async => throw StateError('读取失败');
}

class _BrokenSkills extends Skills {
  @override
  Future<List<Skill>> build() async => throw StateError('读取失败');
}

class _BrokenWorkspaces extends WorkspaceStore {
  @override
  Future<List<Workspace>> build() async => throw StateError('读取失败');
}

final _refProvider = Provider<Ref>((ref) => ref);

void main() {
  late Ref ref;

  setUp(() {
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        mcpServersProvider.overrideWith(_BrokenServers.new),
        skillsProvider.overrideWith(_BrokenSkills.new),
        workspaceStoreProvider.overrideWith(_BrokenWorkspaces.new),
      ],
    );
    addTearDown(container.dispose);
    ref = container.read(_refProvider);
  });

  const args = <String, Object?>{
    'name': 'x',
    'enabled': true,
    'config': <String, Object?>{'url': 'http://localhost'},
  };

  for (final action in McpManageActions.all) {
    test('manage_mcp $action 的异步错误作为工具错误返回', () async {
      final result = await runMcpManageTool(ref, {...args, 'action': action});
      expect(result.isError, isTrue);
      expect(result.text, contains('"success":false'));
    });
  }

  test('manage_mcp 未知 action 返回结构化 INVALID_CONFIG', () async {
    final result = await runMcpManageTool(ref, {...args, 'action': 'explode'});
    expect(result.isError, isTrue);
    expect(result.text, contains('INVALID_CONFIG'));
    expect(result.text, contains('"errorInfo"'));
  });

  for (final action in ['list', 'add', 'update', 'remove', 'toggle']) {
    test('skill_manage $action 的异步错误作为工具错误返回', () async {
      final result = await runSkillManageTool(ref, {...args, 'action': action});
      expect(result.isError, isTrue);
      expect(result.text, contains('skill_manage 执行失败'));
    });
  }
}
