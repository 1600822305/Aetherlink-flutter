import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/shared/mcp_client/mcp_redaction.dart';

void main() {
  group('敏感键识别', () {
    test('命中常见凭据键名，不误伤普通键', () {
      expect(isSensitiveMcpKey('Authorization'), isTrue);
      expect(isSensitiveMcpKey('GITHUB_TOKEN'), isTrue);
      expect(isSensitiveMcpKey('api-key'), isTrue);
      expect(isSensitiveMcpKey('apiKey'), isTrue);
      expect(isSensitiveMcpKey('accessToken'), isTrue);
      expect(isSensitiveMcpKey('X-Api-Key'), isTrue);
      expect(isSensitiveMcpKey('author'), isFalse);
      expect(isSensitiveMcpKey('monkey'), isFalse);
      expect(isSensitiveMcpKey('path'), isFalse);
      expect(isSensitiveMcpKey('command'), isFalse);
    });
  });

  group('URL 与文本脱敏', () {
    test('隐藏 URL 用户信息与敏感查询参数', () {
      final out = redactMcpUrl(
        'https://user:pass@example.com/mcp?token=abc123&mode=fast',
      );
      expect(out, isNot(contains('pass')));
      expect(out, isNot(contains('abc123')));
      expect(out, contains('mode=fast'));
    });

    test('隐藏 Bearer 与常见凭据前缀', () {
      expect(
        redactMcpText('请求失败：Authorization: Bearer sk-abcdefghijkl'),
        isNot(contains('sk-abcdefghijkl')),
      );
      expect(
        redactMcpText('token ghp_ABCDEFGHIJKLMNOP 泄露'),
        isNot(contains('ghp_ABCDEFGHIJKLMNOP')),
      );
    });

    test('键值形式只隐藏敏感键', () {
      final out = redactMcpText('API_KEY=secret-value mode=fast');
      expect(out, isNot(contains('secret-value')));
      expect(out, contains('mode=fast'));
    });
  });

  group('参数与命令行脱敏', () {
    test('直接与桥接完整配置只保留自定义键名和安全参数，不修改执行参数', () {
      const config = {
        'env': {'CUSTOM_VAR': 'opaque-secret', 'UNSET': null},
        'headers': {'X-Custom': 'opaque-secret'},
        'args': ['--token', 'opaque-secret', '--mode', 'local'],
      };
      const direct = {'action': 'update', 'id': 'x', 'config': config};
      const bridge = {
        'action': 'call',
        'server': '@aether/settings',
        'tool': 'manage_mcp',
        'arguments': direct,
      };
      for (final entry in {
        'manage_mcp': direct,
        'mcp_bridge': bridge,
      }.entries) {
        final raw = jsonEncode(entry.value);
        final safe = safeToolArgsText(raw, toolName: entry.key);
        expect(safe, isNot(contains('opaque-secret')));
        expect(safe, contains('CUSTOM_VAR'));
        expect(safe, contains('X-Custom'));
        expect(safe, contains('local'));
        expect(safeToolArgsText(safe, toolName: entry.key), safe);
        expect(jsonEncode(redactMcpArguments(entry.value)), safe);
        expect(jsonEncode(entry.value), raw);
      }
    });

    test('敏感键的值整体隐藏，其余值保留', () {
      final out = redactMcpArguments({
        'command': 'npx',
        'env': {'TOKEN': 'x'},
        'headers': {'Authorization': 'Bearer y'},
        'path': '/root/project',
      });
      expect(out['command'], 'npx');
      expect(out['path'], '/root/project');
      expect((out['env'] as Map)['TOKEN'], kMcpRedacted);
      expect((out['headers'] as Map)['Authorization'], kMcpRedacted);
    });

    test('命令行凭据被隐藏', () {
      final out = redactMcpCommandArgs([
        '-y',
        '--token=cli-secret',
        '--api-key',
        'next-secret',
        '/root',
      ]);
      expect(out, isNot(contains('cli-secret')));
      expect(out, isNot(contains('next-secret')));
      expect(out, contains('/root'));
    });

    test('混合类型参数、合并的敏感开关与自定义请求头也要脱敏', () {
      final safe = redactMcpArguments({
        'config': {
          'args': [
            '--port',
            8080,
            '--token',
            'opaque-value',
            '--api-key opaque-value',
            '--header',
            'X-Custom: opaque-value',
            '--password=opaque-value',
          ],
        },
      });
      expect(jsonEncode(safe), isNot(contains('opaque-value')));
      expect(jsonEncode(safe), contains('8080'));
    });
  });

  group('流式参数策略', () {
    test('普通工具未闭合片段保留安全字段', () {
      final out = safeToolArgsText(
        '{"path":"/root/a.txt","content":"hello',
        toolName: 'write',
      );
      expect(out, contains('/root/a.txt'));
      expect(out, contains('hello'));
    });

    test('普通工具未闭合片段隐藏敏感键的值', () {
      final out = safeToolArgsText(
        '{"command":"npx","env":{"TOKEN":"abc',
        toolName: 'terminal_execute',
      );
      expect(out, contains('npx'));
      expect(out, isNot(contains('abc')));
    });

    test('MCP 管理类工具未闭合片段只给占位符', () {
      final out = safeToolArgsText(
        '{"action":"add","config":{"headers":{"A":"b',
        toolName: 'manage_mcp',
      );
      expect(out, kStreamingArgsPlaceholder);
    });

    test('完整 JSON 一律按键脱敏（不论工具）', () {
      final out = safeToolArgsText(
        '{"headers":{"Authorization":"Bearer x"},"path":"/root"}',
        toolName: 'manage_mcp',
      );
      expect(out, isNot(contains('Bearer x')));
      expect(out, contains('/root'));
    });
  });

  group('参数 JSON 安全视图', () {
    test('完整 JSON 按键脱敏', () {
      final out = redactMcpArgumentsJson(
        '{"command":"npx","env":{"TOKEN":"secret"},"path":"/root"}',
      );
      expect(out, isNot(contains('secret')));
      expect(out, contains('/root'));
    });

    test('未闭合片段退化为文本脱敏', () {
      final out = redactMcpArgumentsJson(
        '{"headers":{"Authorization":"Bearer abc',
      );
      expect(out, isNot(contains('Bearer abc')));
    });
  });
}
