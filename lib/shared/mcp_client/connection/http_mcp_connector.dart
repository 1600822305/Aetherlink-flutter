import 'package:dio/dio.dart';

import 'package:aetherlink_flutter/core/network/dio_client.dart';
import 'package:aetherlink_flutter/core/network/network_proxy_config.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';
import 'package:aetherlink_flutter/shared/mcp_client/connection/mcp_connector.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_client.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_exceptions.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_server_kind.dart';
import 'package:aetherlink_flutter/shared/mcp_client/transport/sse_client_transport.dart';
import 'package:aetherlink_flutter/shared/mcp_client/transport/streamable_http_transport.dart';

/// Builds the [Dio] used for MCP transport. Mechanical plumbing only: a short
/// connect timeout (so an unreachable active server fails fast instead of
/// stalling the turn), and no global receive timeout (the legacy SSE GET stream
/// is long-lived; per-request liveness is enforced by [McpClient]).
Dio buildMcpDio({NetworkProxyConfig? proxy}) => buildAppDio(
  proxy: proxy,
  options: BaseOptions(connectTimeout: const Duration(seconds: 15)),
);

/// Connects to servers reached over HTTP (Streamable HTTP / legacy SSE).
class HttpMcpConnector implements CancellableMcpConnector {
  HttpMcpConnector({required Dio Function() dio}) : _dio = dio;

  /// 每次建连时取：代理设置变更后新连接自动用新配置，不必重建整个连接池。
  final Dio Function() _dio;

  @override
  bool supports(McpServer server) => server.isHttp;

  @override
  bool get connectsEagerly => false;

  @override
  Future<McpClient> connect(
    McpServer server, {
    required void Function(String line) onLog,
    Future<void>? cancelSignal,
  }) {
    final baseUrl = server.baseUrl?.trim();
    if (baseUrl == null || baseUrl.isEmpty) {
      throw const McpTransportException('远程 MCP 服务器缺少 URL');
    }
    final uri = Uri.parse(baseUrl);
    final dio = _dio();
    // Web `normalizeServerType`: only `streamableHttp` uses the Streamable HTTP
    // transport; `sse` and the deprecated `httpStream` both use legacy SSE.
    final transport = server.type == McpServerType.streamableHttp
        ? StreamableHttpTransport(dio: dio, url: uri, headers: server.headers)
        : SseClientTransport(dio: dio, url: uri, headers: server.headers);
    return connectOrClose(
      McpClient(transport: transport, requestTimeout: server.requestTimeout),
      cancelSignal: cancelSignal,
    );
  }
}
