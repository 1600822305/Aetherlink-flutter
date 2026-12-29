import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/app/di/mcp_connection_access.dart';
import 'package:aetherlink_flutter/app/di/mcp_servers_access.dart';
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
    testWidgets('窄屏档案页区分已接入、已发现和当前模式的装载资格 ${mode.name}', (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      const server = McpServer(
        id: 's',
        name: 'qa',
        type: McpServerType.sse,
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
      expect(
        find.textContaining('已配置 · 已启用 · 已运行 · 已接入 · 已发现 1 个可用'),
        findsOneWidget,
      );
      final loaded =
          mode == AgentSessionMode.code || mode == AgentSessionMode.auto;
      expect(find.textContaining(loaded ? '已装载' : '未装载'), findsOneWidget);
      await tester.tap(find.byTooltip('连接与诊断'));
      await tester.pumpAndSettle();
      expect(find.text('测试连接并刷新工具'), findsOneWidget);
      expect(find.text('重启并重新发现'), findsOneWidget);
      await tester.tap(find.text('查看脱敏日志'));
      await tester.pumpAndSettle();
      expect(find.text('暂无进程日志'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await pool.dispose();
    });
  }
}
