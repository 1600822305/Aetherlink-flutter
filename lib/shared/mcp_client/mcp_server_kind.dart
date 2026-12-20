import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';

/// 服务器按传输方式的分类——全仓唯一的判定处，调用方不要再自己比 `type`。
extension McpServerKind on McpServer {
  /// HTTP 传输：`streamableHttp`，以及走旧版 HTTP+SSE 的 `sse` / `httpStream`。
  bool get isHttp =>
      type == McpServerType.sse ||
      type == McpServerType.streamableHttp ||
      type == McpServerType.httpStream;

  /// 本地子进程（stdin/stdout 上的 JSON-RPC）。
  bool get isStdio => type == McpServerType.stdio;

  /// 需要建立连接的外部服务器（区别于进程内执行的内置 `inMemory`）。
  bool get isExternal => isHttp || isStdio;

  /// 单次请求的超时（未配置时 60 秒）。
  Duration get requestTimeout => Duration(seconds: timeout ?? 60);
}
