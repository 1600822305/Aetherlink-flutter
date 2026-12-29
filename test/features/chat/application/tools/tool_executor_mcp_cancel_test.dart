import 'dart:convert';
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:drift/native.dart';
import 'package:aetherlink_flutter/core/database/app_database.dart';
import 'package:aetherlink_flutter/core/database/database_provider.dart';
import 'package:aetherlink_flutter/app/di/agent_runtime_access.dart';
import 'package:aetherlink_flutter/app/di/agent_hooks_access.dart';
import 'package:aetherlink_flutter/features/chat/application/tools/tool_confirmation.dart';
import 'package:aetherlink_flutter/app/di/dynamic_tool_catalog.dart';
import 'package:aetherlink_flutter/app/di/mcp_binding_access.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_profile_providers.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_seed_providers.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_profile.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_task.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_event.dart';
import 'package:aetherlink_flutter/features/settings/application/mcp_servers_controller.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/mcp_manage_approval.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/mcp_manage_diagnostics.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/mcp_manage_tool.dart';
import 'package:aetherlink_flutter/app/di/mcp_connection_access.dart';
import 'package:aetherlink_flutter/features/chat/application/tools/tool_executor.dart';
import 'package:aetherlink_flutter/features/chat/application/tools/tool_routes.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';
import 'package:aetherlink_flutter/shared/mcp_client/connection/mcp_connection_manager.dart';
import 'package:aetherlink_flutter/shared/mcp_client/connection/mcp_connector.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_client.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_server_kind.dart';
import 'package:aetherlink_flutter/shared/mcp_client/transport/mcp_transport.dart';

/// Answers the handshake; a `tools/call` is answered only when [answersCalls].
class _Transport implements McpTransport {
  _Transport({required this.answersCalls});

  final bool answersCalls;
  final _controller = StreamController<Map<String, Object?>>.broadcast();
  final sent = <Map<String, Object?>>[];

  @override
  Stream<Map<String, Object?>> get messages => _controller.stream;

  @override
  Future<void> start() async {}

  @override
  void setProtocolVersion(String version) {}

  @override
  Future<void> send(Map<String, Object?> message) async {
    sent.add(message);
    final id = message['id'];
    if (id == null) return;
    final isCall = message['method'] == 'tools/call';
    if (isCall && !answersCalls) return;
    _controller.add({
      'jsonrpc': '2.0',
      'id': id,
      'result': {
        if (message['method'] == 'tools/list')
          'tools': [
            {'name': 'echo'},
          ],
        if (isCall)
          'content': [
            {'type': 'text', 'text': 'done'},
          ],
      },
    });
  }

  @override
  Future<void> close() async {
    if (!_controller.isClosed) await _controller.close();
  }
}

class _Connector implements McpConnector {
  _Connector(this.transport);

  final _Transport transport;

  @override
  bool get connectsEagerly => false;

  @override
  bool supports(McpServer server) => server.isExternal;

  @override
  Future<McpClient> connect(
    McpServer server, {
    required void Function(String line) onLog,
  }) {
    onLog('X-Custom: private-value');
    onLog('x' * 8200 + 'private-value');
    return connectOrClose(McpClient(transport: transport));
  }
}

final _refProvider = Provider<Ref>((ref) => ref);

const _server = McpServer(
  id: 's',
  name: 'remote',
  type: McpServerType.streamableHttp,
  isActive: true,
);

void main() {
  Future<({ChatToolExecutor executor, _Transport transport})> setUpExecutor({
    required bool answersCalls,
  }) async {
    final transport = _Transport(answersCalls: answersCalls);
    final manager = McpConnectionManager(connectors: [_Connector(transport)]);
    final container = ProviderContainer(
      overrides: [mcpConnectionManagerProvider.overrideWithValue(manager)],
    );
    addTearDown(() async {
      await manager.dispose();
      container.dispose();
    });
    final executor = ChatToolExecutor(
      () => container.read(_refProvider),
      assistantId: () => 'assistant',
    );
    await manager.listTools(_server);
    return (executor: executor, transport: transport);
  }

  group('MCP 管理闭环', () {
    late AppDatabase db;
    late Ref ref;
    late _Transport transport;
    const a = AgentProfile(
      id: 'a',
      name: 'A',
      emoji: '',
      systemPrompt: '',
      tools: {},
    );
    const b = AgentProfile(
      id: 'b',
      name: 'B',
      emoji: '',
      systemPrompt: '',
      tools: {},
    );
    const add = {
      'action': 'add',
      'name': 'example',
      'config': {
        'url': 'https://example.org',
        'headers': {'X-Custom': 'private-value'},
      },
      'attach': 'current_profile',
    };
    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      transport = _Transport(answersCalls: true);
      final manager = McpConnectionManager(connectors: [_Connector(transport)]);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          mcpConnectionManagerProvider.overrideWithValue(manager),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await manager.dispose();
        await db.close();
      });
      ref = container.read(_refProvider);
      await ref.read(agentSeedProvider.future);
      final profiles = ref.read(agentProfilesProvider.notifier);
      await profiles.upsert(a);
      await profiles.upsert(b);
      await ref.read(mcpServersProvider.future);
    });
    Future<Map<String, dynamic>> manage(
      McpTaskContext task,
      Map<String, Object?> args,
    ) async {
      final check = await captureMcpApprovalSnapshot(ref, args, task: task);
      expect(check.error, isNull, reason: check.error?.message);
      final result = await runMcpManageTool(
        ref,
        args,
        task: task,
        approvalSnapshot: check.snapshot,
      );
      expect(result.isError, isFalse, reason: result.text);
      expect(result.text, isNot(contains('private-value')));
      return jsonDecode(result.text)['data'] as Map<String, dynamic>;
    }

    test('从零接入、缓存、发现、装载和撤销在同一任务生效，跨档案绑定独立', () async {
      final catalog = await createAgentRunCatalog(
        () => ref,
        a,
        mode: AgentSessionMode.code,
        taskId: 'task',
      );
      expect(catalog.routes, isNot(contains('load_mcp_tools')));
      final task = catalog.task!;
      ref.read(selectedAgentProfileIdProvider.notifier).select('b');
      final added = await manage(task, add);
      final id = added['id'] as String;
      expect(added['attached'], isTrue);
      expect(
        (await manage(task, {'action': 'tools', 'id': id}))['toolCount'],
        isNull,
      );
      await manage(task, {'action': 'get', 'id': id});
      await manage(task, {'action': 'status', 'id': id});
      await manage(task, {'action': 'logs', 'id': id});
      expect(transport.sent, isEmpty);
      await ref
          .read(agentProfilesProvider.notifier)
          .upsert(a.copyWith(name: 'edited'));
      expect((await McpBindings(ref).profile('a'))!.mcpServerIds, contains(id));
      expect((await McpBindings(ref).profile('b'))!.mcpServerIds, isEmpty);
      expect(
        (await manage(task, {'action': 'test', 'id': id}))['toolCount'],
        1,
      );
      final logs = await manage(task, {'action': 'logs', 'id': id});
      expect(logs['truncated'], true);
      expect((logs['logs'] as String).length, 8000);
      expect(
        mcpManageNeedsConfirmation({'action': 'tools', 'refresh': true}),
        isTrue,
      );
      expect(
        (await manage(task, {
          'action': 'tools',
          'refresh': true,
          'id': id,
        }))['handshake'],
        'reused',
      );
      final current = await catalog.syncToMode(AgentSessionMode.code);
      final executor = ChatToolExecutor(
        () => ref,
        assistantId: () => '',
        mcpTask: task,
      );
      final load = await executor.runTool(
        current.routes['load_mcp_tools']!,
        'load_mcp_tools',
        {'server': 'example'},
      );
      expect(load.isError, isFalse);
      final event = ToolCallEvent(
        id: 'event',
        seq: 1,
        at: DateTime(2026),
        toolName: 'load_mcp_tools',
        state: AgentToolCallState.success,
        argSummary: 'example',
        argsDetail: '{"server":"example"}',
        resultDetail: load.text,
      );
      final keys = activatedMcpServerKeysFromEvents([
        event,
      ], current.mcpServers);
      expect(keys, {mcpDeferredKey(id)});
      expect(
        activatedMcpServerKeysFromEvents(
          [event],
          [current.mcpServers.single.copyWith(id: 'new')],
        ),
        isEmpty,
      );
      final name = current.deferred[keys.single]!.single.name;
      expect(current.definitionsFor(keys).any((t) => t.name == name), isTrue);
      task.loadedServerIds = {id};
      final route = current.routes[name]!;
      expect((await executor.runTool(route, name, {})).text, 'done');
      expect(
        (await catalog.syncToMode(AgentSessionMode.ask)).routes,
        isNot(contains(name)),
      );
      await manage(McpTaskContext('b'), {'action': 'attach', 'id': id});
      final otherCatalog = await createAgentRunCatalog(
        () => ref,
        b,
        mode: AgentSessionMode.code,
        taskId: 'other-task',
      );
      final otherTask = otherCatalog.task!..loadedServerIds = {id};
      final other = ChatToolExecutor(
        () => ref,
        assistantId: () => '',
        mcpTask: otherTask,
      );
      final otherRoute = otherCatalog.routes[name]!;
      await manage(task, {'action': 'detach', 'id': id});
      expect((await executor.runTool(route, name, {})).isError, isTrue);
      expect((await other.runTool(otherRoute, name, {})).text, 'done');
      expect(
        (await catalog.syncToMode(AgentSessionMode.code)).routes,
        isNot(contains(name)),
      );
      expect((await McpBindings(ref).profile('b'))!.mcpServerIds, contains(id));
      expect(
        (await ref.read(mcpServersProvider.future)).single.isActive,
        isTrue,
      );
      final chat = ChatToolExecutor(() => ref, assistantId: () => 'chat');
      expect((await chat.runTool(route, name, {})).text, 'done');
      await manage(task, {'action': 'toggle', 'id': id, 'enabled': false});
      expect((await chat.runTool(route, name, {})).isError, isTrue);
      expect((await other.runTool(otherRoute, name, {})).isError, isTrue);
      await manage(task, {'action': 'toggle', 'id': id, 'enabled': true});
      expect((await McpBindings(ref).profile('b'))!.mcpServerIds, contains(id));
      await manage(task, {'action': 'remove', 'id': id});
      expect((await McpBindings(ref).profile('b'))!.mcpServerIds, isEmpty);
    });

    test('查重只返回候选 ID，直连和桥接审批绑定原名、ID 和配置', () async {
      final task = McpTaskContext('a');
      final id = (await manage(task, add))['id'] as String;
      final result = await manage(task, {
        'action': 'validate',
        'name': 'alias',
        'config': add['config'],
      });
      expect(result['possibleDuplicateIds'], [id]);
      expect(result['nextAction'], 'get');
      expect(transport.sent, isEmpty);
      await manage(task, {'action': 'test', 'id': id});
      final server = (await ref.read(mcpServersProvider.future)).single;
      final route = externalToolRoute(server, 'echo');
      const bridge = BridgeToolRoute();
      const args = {'action': 'call', 'server': 'example', 'tool': 'echo'};
      final direct = await prepareMcpApproval(ref, route, {});
      final viaBridge = await prepareMcpApproval(ref, bridge, args);
      expect(direct.snapshot!.scopeKey, viaBridge.snapshot!.scopeKey);
      expect(
        permissionOfToolRoute(route, 'example-echo--suffix'),
        'mcp:example/echo',
      );
      expect(toolNeedsConfirmation(route, 'example-echo', {}), isTrue);
      expect(
        toolConfirmSummary('example-echo', {}, snapshot: direct.snapshot),
        contains(id),
      );
      expect(direct.snapshot!.scopeKey, isNot(contains('private-value')));
      final executor = ChatToolExecutor(() => ref, assistantId: () => 'chat');
      expect(
        (await executor.runTool(
          bridge,
          bridge.toolName,
          args,
          mcpApprovalSnapshot: viaBridge.snapshot,
        )).text,
        'done',
      );
      await manage(task, {
        'action': 'update',
        'id': id,
        'config': {'timeout': 88},
      });
      final changed = await prepareMcpApproval(ref, bridge, args);
      expect(changed.snapshot!.scopeKey, isNot(viaBridge.snapshot!.scopeKey));
      expect(
        (await executor.runTool(
          bridge,
          bridge.toolName,
          args,
          mcpApprovalSnapshot: viaBridge.snapshot,
        )).isError,
        isTrue,
      );
      expect(
        (await executor.runTool(route, 'example-echo', {})).isError,
        isTrue,
      );
      expect(
        transport.sent.where((m) => m['method'] == 'tools/call'),
        hasLength(1),
      );
    });

    test('只改接入范围不重建其它档案目录，重复操作不写档案，事务回滚保留连接', () async {
      final task = McpTaskContext('a');
      final id = (await manage(task, add))['id'] as String;
      await manage(task, {'action': 'test', 'id': id});
      final catalog = await createAgentRunCatalog(
        () => ref,
        a,
        mode: AgentSessionMode.code,
        taskId: 't',
      );
      final before = catalog.current;
      await manage(task, {'action': 'tools', 'id': id, 'refresh': true});
      expect(await catalog.syncToMode(AgentSessionMode.code), same(before));
      expect(
        (await catalog.syncToMode(AgentSessionMode.plan)).mcpServers,
        isEmpty,
      );
      await db.customStatement(
        "CREATE TRIGGER no_writes BEFORE UPDATE ON agent_profile_rows BEGIN SELECT RAISE(ABORT, 'failed'); END",
      );
      await manage(task, {'action': 'attach', 'id': id});
      await manage(McpTaskContext('b'), {'action': 'detach', 'id': id});
      final remove = {'action': 'remove', 'id': id};
      final check = await captureMcpApprovalSnapshot(ref, remove, task: task);
      final failed = await runMcpManageTool(
        ref,
        remove,
        task: task,
        approvalSnapshot: check.snapshot,
      );
      expect(failed.isError, isTrue);
      expect(await catalog.syncToMode(AgentSessionMode.code), same(before));
      final name = before.deferred[mcpDeferredKey(id)]!.single.name;
      task.loadedServerIds = {id};
      final executor = ChatToolExecutor(
        () => ref,
        assistantId: () => '',
        mcpTask: task,
      );
      expect(
        (await executor.runTool(before.routes[name]!, name, {})).text,
        'done',
      );
      expect(
        transport.sent.where((m) => m['method'] == 'initialize'),
        hasLength(1),
      );
    });

    test('诊断按连接、握手和发现阶段给出安全错误，不回显原始内容', () {
      for (final (reason, stage, code) in [
        ('HTTP 401', 'connect', 'AUTH_FAILED'),
        ('command not found', 'connect', 'COMMAND_NOT_FOUND'),
        ('请求超时', 'connect', 'CONNECT_TIMEOUT'),
        ('invalid protocol', 'handshake', 'HANDSHAKE_FAILED'),
        ('list rejected', 'discovery', 'DISCOVERY_FAILED'),
      ]) {
        final error = mcpDiagnosticError('$reason private-value', stage);
        expect(error.code, code);
        expect(error.stage, stage);
        expect(error.message, isNot(contains('private-value')));
      }
    });

    test('无任务档案、档案写入或引用清理失败均不留下部分配置', () async {
      final task = McpTaskContext('a');
      expect(
        (await captureMcpApprovalSnapshot(ref, add)).error?.code,
        'PROFILE_REQUIRED',
      );
      Future<void> failWrites() => db.customStatement(
        "CREATE TRIGGER fail_update BEFORE UPDATE ON agent_profile_rows BEGIN SELECT RAISE(ABORT, 'failed'); END",
      );
      Future<void> attempt(Map<String, Object?> args) async {
        final check = await captureMcpApprovalSnapshot(ref, args, task: task);
        expect(check.snapshot, isNotNull);
        final result = await runMcpManageTool(
          ref,
          args,
          task: task,
          approvalSnapshot: check.snapshot,
        );
        expect(result.text, contains('PERSISTENCE_FAILED'));
      }

      await failWrites();
      await attempt(add);
      ref.invalidate(mcpServersProvider);
      expect(await ref.read(mcpServersProvider.future), isEmpty);
      await db.customStatement('DROP TRIGGER fail_update');
      final id = (await manage(task, add))['id'] as String;
      await failWrites();
      await attempt({'action': 'remove', 'id': id});
      ref.invalidate(mcpServersProvider);
      expect((await ref.read(mcpServersProvider.future)).single.id, id);
      expect((await McpBindings(ref).profile('a'))!.mcpServerIds, contains(id));
      expect(transport.sent, isEmpty);
    });
  });

  test('外部工具正常返回结果', () async {
    final (:executor, transport: _) = await setUpExecutor(answersCalls: true);

    final result = await executor.runTool(
      const RemoteToolRoute(_server, 'echo'),
      'remote-echo',
      const {},
    );

    expect(result.isError, isFalse);
    expect(result.text, 'done');
  });

  test('取消信号让在途的外部工具调用立即以「已取消」结束，并通知服务端', () async {
    final (:executor, :transport) = await setUpExecutor(answersCalls: false);
    final cancel = Completer<void>();

    final pending = executor.runTool(
      const StdioToolRoute(_server, 'echo'),
      'remote-echo',
      const {},
      cancelSignal: cancel.future,
    );
    await pumpEventQueue();
    cancel.complete();
    final result = await pending.timeout(const Duration(seconds: 2));

    expect(result.isError, isTrue);
    expect(result.text, '工具 remote-echo 调用已取消');
    expect(transport.sent.last['method'], 'notifications/cancelled');
  });
}
