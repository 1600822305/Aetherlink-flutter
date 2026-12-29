import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/settings/domain/mcp_config_validator.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';

McpConfigValidation validate(
  Map<String, Object?> config, {
  String name = 'demo',
}) => validateMcpServerConfig(id: 'mcp_1', name: name, config: config);

void main() {
  group('配置校验', () {
    test('合法 stdio 与远程配置通过', () {
      final stdio = validate({
        'command': 'npx',
        'args': ['-y', 'pkg'],
        'env': {'KEY': 'value'},
      });
      expect(stdio.isValid, isTrue);
      expect(stdio.server!.type, McpServerType.stdio);
      expect(stdio.server!.command, 'npx');

      final remote = validate({
        'type': 'streamableHttp',
        'url': 'https://example.com/mcp',
        'headers': {'Authorization': 'Bearer x'},
      });
      expect(remote.isValid, isTrue);
      expect(remote.server!.type, McpServerType.streamableHttp);
      expect(remote.server!.baseUrl, 'https://example.com/mcp');
    });

    test('缺省类型按字段推断', () {
      expect(
        validate({'url': 'https://example.com/mcp'}).server!.type,
        McpServerType.sse,
      );
      expect(validate({'command': 'uvx'}).server!.type, McpServerType.stdio);
    });

    test('拒绝空配置、未知类型、inMemory 与保留名称', () {
      expect(validate(const {}).isValid, isFalse);
      expect(validate({'type': 'carrier-pigeon'}).isValid, isFalse);
      expect(validate({'type': 'inMemory'}).isValid, isFalse);
      expect(
        validate({'command': 'npx'}, name: '@aether/settings').isValid,
        isFalse,
      );
    });

    test('拒绝冲突的传输字段', () {
      final both = validate({
        'command': 'npx',
        'url': 'https://example.com/mcp',
      });
      expect(both.isValid, isFalse);
      expect(both.summary, contains('不能同时出现'));

      expect(
        validate({
          'type': 'stdio',
          'url': 'https://example.com/mcp',
          'command': 'npx',
        }).isValid,
        isFalse,
      );
      expect(
        validate({
          'type': 'sse',
          'url': 'https://example.com/mcp',
          'command': 'npx',
        }).isValid,
        isFalse,
      );
    });

    test('stdio 需要非空 command，远程需要有效 HTTP(S) URL', () {
      expect(validate({'type': 'stdio'}).isValid, isFalse);
      expect(validate({'command': '   '}).isValid, isFalse);
      expect(validate({'url': 'ftp://example.com'}).isValid, isFalse);
      expect(validate({'url': 'not-a-url'}).isValid, isFalse);
    });

    test('字段类型与超时约束', () {
      expect(validate({'command': 'npx', 'args': 'oops'}).isValid, isFalse);
      expect(validate({'command': 'npx', 'env': 'oops'}).isValid, isFalse);
      expect(
        validate({'url': 'https://example.com', 'headers': 'oops'}).isValid,
        isFalse,
      );
      expect(
        validate({'url': 'https://example.com', 'timeout': 0}).isValid,
        isFalse,
      );
      expect(
        validate({'url': 'https://example.com', 'timeout': 30}).isValid,
        isTrue,
      );
    });

    test('base 存在时继承关联字段', () {
      const base = McpServer(
        id: 'mcp_1',
        name: 'demo',
        type: McpServerType.stdio,
        isActive: true,
        command: 'npx',
        disabledTools: ['danger'],
        tags: ['x'],
      );
      final result = validateMcpServerConfig(
        id: 'mcp_1',
        name: 'demo',
        config: {'command': 'uvx'},
        base: base,
      );
      expect(result.isValid, isTrue);
      expect(result.server!.disabledTools, ['danger']);
      expect(result.server!.tags, ['x']);
      expect(result.server!.isActive, isTrue);
    });
  });

  test('配置查重不泄露凭据，目标改变时提示复用的键', () {
    const server = McpServer(
      id: 's',
      name: 'service',
      type: McpServerType.sse,
      baseUrl: 'https://a.example/mcp',
      headers: {'X-Custom': 'private-value'},
    );
    final same = server.copyWith(timeout: 120, type: McpServerType.httpStream);
    expect(mcpSameLaunchTarget(server, same), isTrue);
    expect(reusedMcpCredentialKeys(server, same), isEmpty);
    final other = server.copyWith(baseUrl: 'https://b.example/mcp');
    expect(reusedMcpCredentialKeys(server, other), ['X-Custom']);
    expect(
      reusedMcpCredentialKeys(
        server,
        other.copyWith(headers: {'X-Custom': 'new'}),
      ),
      isEmpty,
    );
    final merged = mergeMcpConfigView(
      {
        'command': 'node',
        'cwd': 'a',
        'env': {'TOKEN': 'private-value'},
      },
      {'cwd': 'b'},
    );
    expect(merged.credentialsDropped, isTrue);
    expect(merged.config['env'], isNull);
  });

  group('局部合并', () {
    const current = <String, Object?>{
      'type': 'streamableHttp',
      'url': 'https://a.example.com/mcp',
      'headers': {'A': '1', 'B': '2'},
      'timeout': 30,
    };

    test('未指定字段保留，headers 按键合并且 null 删键', () {
      final merged = mergeMcpConfigView(current, {
        'headers': {'B': null, 'C': '3'},
      });
      expect(merged.config['url'], 'https://a.example.com/mcp');
      expect(merged.config['timeout'], 30);
      expect(merged.config['headers'], {'A': '1', 'C': '3'});
      expect(merged.credentialsDropped, isFalse);
    });

    test('显式 null 清除字段，数组整体替换', () {
      final merged = mergeMcpConfigView(current, {
        'timeout': null,
        'args': ['-y'],
      });
      expect(merged.config['timeout'], isNull);
      expect(merged.config['args'], ['-y']);
    });

    test('目标变更且未显式给凭据时清空旧凭据', () {
      final merged = mergeMcpConfigView(current, {
        'url': 'https://b.example.com/mcp',
      });
      expect(merged.credentialsDropped, isTrue);
      expect(merged.config['headers'], isNull);
    });

    test('目标变更时 patch 的凭据视为新目标全量，不继承旧键', () {
      final merged = mergeMcpConfigView(current, {
        'url': 'https://b.example.com/mcp',
        'headers': {'A': '9'},
      });
      expect(merged.credentialsDropped, isFalse);
      // 旧键 B 不能跟到新目标：否则旧凭据会被发给新的远程主机。
      expect(merged.config['headers'], {'A': '9'});
    });

    test('目标变更时 null 值的凭据键视为不提供', () {
      final merged = mergeMcpConfigView(current, {
        'url': 'https://b.example.com/mcp',
        'headers': {'A': null},
      });
      expect(merged.config['headers'], isNull);
      expect(merged.credentialsDropped, isTrue);
    });

    test('baseUrl 别名归一到 url', () {
      final merged = mergeMcpConfigView(current, {
        'baseUrl': 'https://c.example.com/mcp',
      });
      expect(merged.config['url'], 'https://c.example.com/mcp');
      expect(merged.config.containsKey('baseUrl'), isFalse);
    });
  });

  group('执行环境', () {
    test('换工作区视为换执行环境', () {
      const server = McpServer(
        id: 'mcp_1',
        name: 'demo',
        type: McpServerType.stdio,
        command: 'npx',
        workspaceId: 'ws-1',
      );
      expect(mcpRunEnvironmentChanged(server, 'ws-1'), isFalse);
      expect(mcpRunEnvironmentChanged(server, 'ws-2'), isTrue);
      expect(mcpRunEnvironmentChanged(server, null), isTrue);
    });
  });
}
