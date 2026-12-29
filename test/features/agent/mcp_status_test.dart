import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/app/di/mcp_connection_access.dart';
import 'package:aetherlink_flutter/app/di/mcp_servers_access.dart';
import 'package:aetherlink_flutter/app/di/mcp_status_access.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_providers.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_event.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_profile.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_task.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/settings/agent_mcp_page.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_tool.dart';
import 'package:aetherlink_flutter/shared/mcp_client/connection/mcp_connection_manager.dart';
import 'package:aetherlink_flutter/shared/mcp_client/connection/mcp_server_runtime.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_discovered_tool.dart';

class _Pool extends McpConnectionManager {
  _Pool() : super(connectors: const []);

  @override
  McpServerRuntimeState stateOf(String serverId, {bool includeLogs = true}) =>
      const McpServerRuntimeState(status: McpServerStatus.running);

  @override
  List<McpDiscoveredTool>? cachedTools(
    McpServer server, {
    bool includeDisabled = false,
  }) => const [
    McpDiscoveredTool(
      toolName: 'echo',
      definition: McpToolDefinition(name: 'qa-echo', description: ''),
    ),
  ];
}

void main() {
  for (final mode in AgentSessionMode.values) {
    testWidgets('窄屏只显示连接状态，任务装载资格按模式计算 ${mode.name}', (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      const server = McpServer(
        id: 's',
        name: 'qa',
        type: McpServerType.sse,
        baseUrl: 'https://qa.example/mcp?token=private',
        isActive: true,
      );
      const profile = AgentProfile(
        id: 'p',
        name: '个人',
        emoji: '',
        systemPrompt: '',
        tools: {},
        mcpServerIds: {'s'},
      );
      final task = AgentTask(
        id: 't',
        profileId: 'p',
        title: '测试',
        workspaceId: 'ws',
        workspaceName: 'ws',
        mode: mode,
        status: AgentTaskStatus.paused,
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
      );
      final pool = _Pool();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            mcpConnectionManagerProvider.overrideWithValue(pool),
            mcpServersProvider.overrideWithBuild(
              (ref, notifier) async => [server],
            ),
            selectedAgentProfileIdProvider.overrideWithValue('p'),
            selectedAgentTaskIdProvider.overrideWithValue('t'),
            agentProfilesProvider.overrideWithBuild(
              (ref, notifier) => [profile],
            ),
            agentTaskProvider('t').overrideWithValue(task),
            agentTaskEventsProvider('t').overrideWith(
              (ref) => Stream.value([
                ToolCallEvent(
                  id: 'e',
                  seq: 1,
                  at: DateTime(2026),
                  toolName: 'load_mcp_tools',
                  state: AgentToolCallState.success,
                  argSummary: 'qa',
                  resultDetail: '{"serverId":"s"}',
                ),
                CompactionEvent(
                  id: 'c',
                  seq: 2,
                  at: DateTime(2026),
                  coveredCount: 1,
                  summary: '压缩',
                ),
              ]),
            ),
          ],
          child: const MaterialApp(home: AgentMcpPage()),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('已接入 1 个'), findsOneWidget);
      expect(find.textContaining('已连接'), findsOneWidget);
      expect(find.textContaining('qa.example'), findsOneWidget);
      expect(find.textContaining('private'), findsNothing);
      expect(
        find.textContaining(RegExp('已配置|已启用|发现|装载|Code / Auto')),
        findsNothing,
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(AgentMcpPage)),
        listen: false,
      );
      final details = container.listen(mcpStatusProvider(server), (_, _) {});
      await tester.pumpAndSettle();
      final loaded =
          mode == AgentSessionMode.code || mode == AgentSessionMode.auto;
      expect(details.read().attached, isTrue);
      expect(details.read().toolCount, 1);
      expect(details.read().loaded, loaded);
      details.close();
      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      expect(find.text('测试连接'), findsOneWidget);
      expect(find.text('重新连接'), findsOneWidget);
      expect(find.text('断开连接'), findsOneWidget);
      await tester.tap(find.text('查看日志'));
      await tester.pumpAndSettle();
      expect(find.text('暂无日志'), findsOneWidget);
      expect(find.textContaining('脱敏'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await pool.dispose();
    });
  }

  testWidgets('未选服务器只显示来源，已选服务器区分全局停用、未启动和按需连接', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const servers = [
      McpServer(
        id: 'a',
        name: 'mtmcp',
        type: McpServerType.sse,
        baseUrl: 'https://a.example/mcp',
      ),
      McpServer(
        id: 'b',
        name: 'mtmcp',
        type: McpServerType.sse,
        baseUrl: 'https://b.example/mcp',
      ),
      McpServer(
        id: 'c',
        name: 'context7',
        type: McpServerType.stdio,
        command: 'npx',
        isActive: true,
      ),
      McpServer(
        id: 'd',
        name: 'remote',
        type: McpServerType.streamableHttp,
        isActive: true,
      ),
    ];
    const profile = AgentProfile(
      id: 'p',
      name: '个人',
      emoji: '',
      systemPrompt: '',
      tools: {},
      mcpServerIds: {'b', 'c', 'd'},
    );
    final pool = McpConnectionManager(connectors: const []);
    addTearDown(pool.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mcpConnectionManagerProvider.overrideWithValue(pool),
          mcpServersProvider.overrideWithBuild(
            (ref, notifier) async => servers,
          ),
          selectedAgentProfileIdProvider.overrideWithValue('p'),
          agentProfilesProvider.overrideWithBuild((ref, notifier) => [profile]),
        ],
        child: const MaterialApp(home: AgentMcpPage()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('已接入 3 个'), findsOneWidget);
    expect(find.text('a.example'), findsOneWidget);
    expect(find.textContaining('全局已停用'), findsOneWidget);
    expect(find.textContaining('b.example'), findsOneWidget);
    expect(find.textContaining('未启动'), findsOneWidget);
    expect(find.textContaining('按需连接'), findsOneWidget);
    expect(find.textContaining(RegExp('已配置|未接入|未运行|待发现|装载')), findsNothing);
    await tester.tap(find.byTooltip('更多操作').at(2));
    await tester.pumpAndSettle();
    expect(find.text('启动'), findsOneWidget);
    expect(find.text('停止'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
