import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:drift/native.dart';
import 'package:aetherlink_flutter/core/database/app_database.dart';
import 'package:aetherlink_flutter/core/database/database_provider.dart';
import 'package:aetherlink_flutter/app/di/app_settings_access.dart';
import 'package:aetherlink_flutter/app/di/mcp_connection_access.dart';
import 'package:aetherlink_flutter/core/platform/device_info_api.dart';
import 'package:aetherlink_flutter/core/platform/platform_providers.dart';
import 'package:aetherlink_flutter/features/chat/application/tools/tool_confirmation.dart';
import 'package:aetherlink_flutter/features/chat/application/tools/tool_executor.dart';
import 'package:aetherlink_flutter/features/chat/application/tools/tool_routes.dart';
import 'package:aetherlink_flutter/features/chat/domain/repositories/chat_repository.dart';
import 'package:aetherlink_flutter/features/settings/application/mcp_servers_controller.dart';
import 'package:aetherlink_flutter/features/workspace/application/workspace_store.dart';
import 'package:aetherlink_flutter/features/workspace/domain/workspace.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';
import 'package:aetherlink_flutter/shared/mcp_client/connection/mcp_connection_manager.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/mcp_manage_tool.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/settings_tools.dart';

class _MobileDevice implements DeviceInfoApi {
  @override
  bool get isDesktop => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Store implements ChatRepository {
  final values = <String, String>{};
  int writes = 0;

  @override
  Future<String?> getSetting(String key) async => values[key];

  @override
  Future<void> saveSetting(String key, String value) async {
    if (key == kMcpServersSettingKey) writes++;
    values[key] = value;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

const _direct = SettingsToolRoute(kMcpManageToolName);
const _bridge = BridgeToolRoute();
const _settings = McpServer(
  id: 'settings',
  name: kSettingsServerName,
  type: McpServerType.inMemory,
  isActive: true,
);
const _server = McpServer(
  id: 'a',
  name: 'alpha',
  type: McpServerType.sse,
  baseUrl: 'https://example.org/mcp',
);

Map<String, Object?> _wrap(Map<String, Object?> inner) => {
  'action': 'call',
  'server': kSettingsServerName,
  'tool': kMcpManageToolName,
  'arguments': inner,
};

void main() {
  late Ref ref;
  late _Store store;
  late ChatToolExecutor executor;

  setUp(() async {
    store = _Store();
    store.values[kMcpServersSettingKey] = jsonEncode([_settings, _server]);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        appSettingsStoreProvider.overrideWithValue(store),
        deviceInfoApiProvider.overrideWithValue(_MobileDevice()),
        mcpConnectionManagerProvider.overrideWithValue(
          McpConnectionManager(connectors: const []),
        ),
      ],
    );
    addTearDown(container.dispose);
    ref = container.read(Provider<Ref>((ref) => ref));
    await ref.read(mcpServersProvider.future);
    executor = ChatToolExecutor(() => ref, assistantId: () => 'chat');
  });

  const remove = {'action': 'remove', 'id': 'a'};
  for (final route in [_direct, _bridge]) {
    final name = route.toolName;
    final args = route is BridgeToolRoute ? _wrap(remove) : remove;
    test('$name 写入缺少快照时拒绝，读取不需要快照', () async {
      expect(toolNeedsConfirmation(route, name, args), isTrue);
      final result = await executor.runTool(route, name, args);
      expect(result.isError, isTrue);
      expect(result.text, contains('CONFIG_CONFLICT'));
      const list = {'action': 'list'};
      final read = await executor.runTool(
        route,
        name,
        route is BridgeToolRoute ? _wrap(list) : list,
      );
      expect(read.isError, isFalse);
      expect(read.text, contains('alpha'));
      expect(store.writes, 0);
    });

    test('$name 审批后目标变化，旧快照不能执行，新快照才可执行', () async {
      final before = await prepareMcpApproval(ref, route, args);
      expect(before.snapshot, isNotNull);
      await ref
          .read(mcpServersProvider.notifier)
          .edit(_server.copyWith(baseUrl: 'https://other.example.org/mcp'));
      final rejected = await executor.runTool(
        route,
        name,
        args,
        mcpApprovalSnapshot: before.snapshot,
      );
      expect(rejected.text, contains('CONFIG_CONFLICT'));
      expect(store.writes, 1);
      final after = await prepareMcpApproval(ref, route, args);
      expect(after.snapshot!.scopeKey, isNot(before.snapshot!.scopeKey));
      final accepted = await executor.runTool(
        route,
        name,
        args,
        mcpApprovalSnapshot: after.snapshot,
      );
      expect(accepted.isError, isFalse, reason: accepted.text);
      expect(store.writes, 2);
      expect((await ref.read(mcpServersProvider.future)).single, _settings);
    });
  }

  test('直连与桥接审批范围一致，不能更换参数或复用给同名的新服务器', () async {
    const update = {
      'action': 'update',
      'name': 'alpha',
      'config': {
        'headers': {'X-Custom': 'original-value'},
      },
    };
    final direct = await prepareMcpApproval(ref, _direct, update);
    final bridge = await prepareMcpApproval(ref, _bridge, _wrap(update));
    expect(direct.snapshot!.scopeKey, bridge.snapshot!.scopeKey);
    final summary = toolConfirmSummary(
      _bridge.toolName,
      _wrap(update),
      snapshot: bridge.snapshot,
    );
    expect(summary, contains('https://example.org/mcp'));
    expect(summary, contains('X-Custom'));
    expect(summary, isNot(contains('original-value')));
    final changed = await executor.runTool(
      _bridge,
      _bridge.toolName,
      _wrap({
        ...update,
        'config': {
          'headers': {'X-Custom': 'another-value'},
        },
      }),
      mcpApprovalSnapshot: bridge.snapshot,
    );
    expect(changed.text, contains('CONFIG_CONFLICT'));
    expect(store.writes, 0);
    final accepted = await executor.runTool(
      _bridge,
      _bridge.toolName,
      _wrap(update),
      mcpApprovalSnapshot: bridge.snapshot,
    );
    expect(accepted.isError, isFalse, reason: accepted.text);
    expect(accepted.text, isNot(contains('original-value')));
    final saved = (await ref.read(mcpServersProvider.future)).last;
    expect(saved.headers?['X-Custom'], 'original-value');
    final approved = await prepareMcpApproval(ref, _direct, update);
    final servers = ref.read(mcpServersProvider.notifier);
    await servers.remove('a');
    await servers.add(saved.copyWith(id: 'b'));
    final rejected = await executor.runTool(
      _direct,
      _direct.toolName,
      update,
      mcpApprovalSnapshot: approved.snapshot,
    );
    expect(rejected.text, contains('CONFIG_CONFLICT'));
    expect(store.writes, 3);
  });

  test('toggle 缺少明确的启停值时不生成审批快照', () async {
    final check = await prepareMcpApproval(
      ref,
      _bridge,
      _wrap({'action': 'toggle', 'id': 'a'}),
    );
    expect(check.snapshot, isNull);
    expect(check.error?.code, 'INVALID_CONFIG');
    expect(store.writes, 0);
  });

  test('目标不唯一、配置读取失败时返回明确错误，不能生成审批快照', () async {
    await ref.read(mcpServersProvider.notifier).add(_server.copyWith(id: 'b'));
    final ambiguous = await prepareMcpApproval(
      ref,
      _bridge,
      _wrap({'action': 'remove', 'name': 'alpha'}),
    );
    expect(ambiguous.error?.code, 'AMBIGUOUS_TARGET');
    expect(ambiguous.snapshot, isNull);
    store.values[kMcpServersSettingKey] = '{';
    ref.invalidate(mcpServersProvider);
    final broken = await prepareMcpApproval(ref, _bridge, _wrap(remove));
    expect(broken.error?.code, 'CONFIG_CONFLICT');
    expect(broken.snapshot, isNull);
    expect(store.writes, 1);
  });

  test('Bridge 调用拒绝模糊名称并在执行前复核禁用工具', () async {
    final args = _wrap(remove);
    final approved = await prepareMcpApproval(ref, _bridge, args);
    final partial = await executor.runTool(_bridge, _bridge.toolName, {
      ...args,
      'server': 'settings',
    }, mcpApprovalSnapshot: approved.snapshot);
    expect(partial.text, contains('唯一完整'));
    await ref
        .read(mcpServersProvider.notifier)
        .edit(_settings.copyWith(disabledTools: [kMcpManageToolName]));
    final disabled = await executor.runTool(
      _bridge,
      _bridge.toolName,
      args,
      mcpApprovalSnapshot: approved.snapshot,
    );
    expect(disabled.text, contains('禁用'));
    expect(store.writes, 1);
  });

  test('启用 stdio 时失效的工作区 ID 不可回退到另一个同名工作区', () async {
    await ref.read(workspaceStoreProvider.future);
    await ref
        .read(workspaceStoreProvider.notifier)
        .open(
          name: 'gone',
          backendType: WorkspaceBackendType.termux,
          root: '/a',
        );
    await ref
        .read(mcpServersProvider.notifier)
        .add(
          const McpServer(
            id: 'stdio',
            name: 'local',
            type: McpServerType.stdio,
            command: 'node',
            workspaceId: 'gone',
          ),
        );
    final check = await prepareMcpApproval(
      ref,
      _bridge,
      _wrap({'action': 'toggle', 'id': 'stdio', 'enabled': true}),
    );
    expect(check.snapshot, isNull);
    expect(check.error?.code, 'WORKSPACE_UNAVAILABLE');
    expect(store.writes, 1);
  });

  test('移动端自动选择的 stdio 环境在等待确认期间变化，拒绝新增', () async {
    await ref.read(workspaceStoreProvider.future);
    final spaces = ref.read(workspaceStoreProvider.notifier);
    await spaces.open(
      name: 'first',
      backendType: WorkspaceBackendType.termux,
      root: '/a',
    );
    final args = _wrap({
      'action': 'add',
      'name': 'stdio',
      'enabled': false,
      'config': {
        'command': 'node',
        'args': ['server.js'],
      },
    });
    final check = await prepareMcpApproval(ref, _bridge, args);
    expect(check.snapshot?.workspace?.name, 'first');
    expect(
      toolConfirmSummary(_bridge.toolName, args, snapshot: check.snapshot),
      contains('first'),
    );
    await spaces.open(
      name: 'second',
      backendType: WorkspaceBackendType.termux,
      root: '/b',
    );
    final rejected = await executor.runTool(
      _bridge,
      _bridge.toolName,
      args,
      mcpApprovalSnapshot: check.snapshot,
    );
    expect(rejected.text, contains('CONFIG_CONFLICT'));
    expect(store.writes, 0);
    final next = await prepareMcpApproval(ref, _bridge, args);
    final result = await executor.runTool(
      _bridge,
      _bridge.toolName,
      args,
      mcpApprovalSnapshot: next.snapshot,
    );
    expect(result.isError, isFalse, reason: result.text);
    expect(
      (await ref.read(mcpServersProvider.future)).last.workspaceId,
      next.snapshot!.workspace!.id,
    );
    expect(store.writes, 1);
  });
}
