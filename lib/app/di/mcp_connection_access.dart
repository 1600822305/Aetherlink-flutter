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

part 'mcp_connection_access.g.dart';

final mcpCatalogChangesProvider = StreamProvider.autoDispose<String>(
  (ref) => ref.watch(mcpConnectionManagerProvider).catalogChanges,
);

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
