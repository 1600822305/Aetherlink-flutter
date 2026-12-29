import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' show StreamProvider;
import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'package:aetherlink_flutter/app/di/mcp_workspace_process_launcher.dart';
import 'package:aetherlink_flutter/app/di/network_proxy_access.dart';
import 'package:aetherlink_flutter/core/network/network_proxy_config.dart';
import 'package:aetherlink_flutter/core/platform/platform_providers.dart';
import 'package:aetherlink_flutter/shared/mcp_client/connection/http_mcp_connector.dart';
import 'package:aetherlink_flutter/shared/mcp_client/connection/mcp_connection_manager.dart';
import 'package:aetherlink_flutter/shared/mcp_client/connection/stdio_mcp_connector.dart';
import 'package:aetherlink_flutter/shared/mcp_client/process/local_process_launcher.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/file_editor_support.dart';

import 'package:aetherlink_flutter/app/di/app_settings_access.dart';
import 'package:aetherlink_flutter/app/di/memory_access.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/agent_control_tools.dart';
import 'package:aetherlink_flutter/features/agent/application/engine/agent_subagent.dart';
import 'package:aetherlink_flutter/features/chat/application/tools/tool_routes.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/builtin_tool_catalog.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/agent_file_tool_definitions.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/load_mcp_tools_tool.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/mcp_bridge_tool.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/skill_read_tool.dart';

part 'mcp_connection_access.g.dart';

const _kConflictKey = 'mcp_tool_name_conflicts_v1';

final _reservedNames = {
  for (final group in kBuiltinMcpTools.values)
    for (final tool in group) tool.name,
  for (final tool in [
    ...kAgentControlToolDefinitions,
    ...kAgentFileToolDefinitions,
  ])
    tool.name,
  kSpawnSubagentToolDefinition.name,
  kEnterPlanModeToolDefinition.name,
  kExitPlanModeToolDefinition.name,
  kReadSkillToolName,
  kLoadMcpToolsToolName,
  kMcpBridgeToolName,
  kBuiltinWebSearchToolName,
  kGenerateImageToolName,
  kGenerateVideoToolName,
  kSearchMemoryToolName,
};

final mcpCatalogChangesProvider = StreamProvider.autoDispose<(String, int)>((
  ref,
) {
  final pool = ref.watch(mcpConnectionManagerProvider);
  return pool.catalogChanges.map((id) => (id, pool.catalogVersion(id)));
});

/// The live connection pool for every external MCP server (HTTP + stdio),
/// shared by the whole app: the chat / agent tool-call loops dispatch through
/// it, and the MCP 设置页 uses it for 测试 / 状态与日志面板. Kept alive so
/// connections are reused; closed when the container disposes.
///
/// It lives in the composition root because no single feature owns it, and
/// because this is where the transports are wired to the rest of the app:
/// stdio processes start in the server's workspace backend when one is
/// selected, otherwise directly on the host where that is possible (desktop).
@Riverpod(keepAlive: true)
McpConnectionManager mcpConnectionManager(Ref ref) {
  Dio? dio;
  NetworkProxyConfig? dioProxy;
  final manager = McpConnectionManager(
    reservedToolNames: _reservedNames,
    readConflicts: () async {
      final value = await ref
          .read(appSettingsStoreProvider)
          .getSetting(_kConflictKey);
      if (value == null) return {};
      final decoded = jsonDecode(value);
      return (decoded as List).whereType<String>().toSet();
    },
    saveConflicts: (names) => ref
        .read(appSettingsStoreProvider)
        .saveSetting(_kConflictKey, jsonEncode(names.toList()..sort())),
    connectors: [
      HttpMcpConnector(
        dio: () {
          final proxy = ref.read(appNetworkProxyConfigProvider);
          if (dio == null || proxy != dioProxy) {
            dio = buildMcpDio(proxy: proxy);
            dioProxy = proxy;
          }
          return dio!;
        },
      ),
      StdioMcpConnector(
        launchers: [
          WorkspaceMcpProcessLauncher((id) => resolveWorkspaceById(ref, id)),
          LocalMcpProcessLauncher(
            isSupported: ref.read(deviceInfoApiProvider).isDesktop,
          ),
        ],
      ),
    ],
  );
  ref.onDispose(manager.dispose);
  return manager;
}
