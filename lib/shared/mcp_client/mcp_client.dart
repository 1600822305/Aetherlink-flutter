import 'dart:async';

import 'package:aetherlink_flutter/shared/domain/mcp_tool.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_discovered_tool.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_exceptions.dart';
import 'package:aetherlink_flutter/shared/mcp_client/transport/mcp_transport.dart';

/// `tools/list` 翻页上限：防止服务端一直返回 nextCursor 造成死循环。
const int _kMaxToolListPages = 50;

/// A connected MCP client speaking JSON-RPC 2.0 over a [McpTransport] — the
/// hand-rolled Dart port of the SDK `Client` (`@modelcontextprotocol/sdk`),
/// since there is no official Dart SDK. Owns the `initialize` handshake and the
/// `tools/list` / `tools/call` calls the chat loop needs; request/response
/// correlation is by JSON-RPC `id`.
///
/// One instance maps to one live connection; `McpConnectionManager` caches
/// them per server and drops them once [closed] completes.
class McpClient {
  McpClient({
    required McpTransport transport,
    Duration requestTimeout = const Duration(seconds: 60),
  }) : _transport = transport,
       _requestTimeout = requestTimeout;

  final McpTransport _transport;
  final Duration _requestTimeout;

  final _pending = <int, Completer<Map<String, Object?>>>{};
  final _closed = Completer<void>();
  StreamSubscription<Map<String, Object?>>? _subscription;
  int _nextId = 0;
  bool _initialized = false;
  Object? _closeError;

  /// Completes once the connection is gone — the transport dropped or
  /// [close] was called. Never completes with an error.
  Future<void> get closed => _closed.future;

  bool get isClosed => _closed.isCompleted;

  /// Why the transport dropped, when it reported a reason.
  Object? get closeError => _closeError;

  /// Called when the server announces its tool list changed
  /// (`notifications/tools/list_changed`), so a cached list can be dropped.
  void Function()? onToolsChanged;

  /// Performs the MCP handshake: subscribes to inbound messages, sends
  /// `initialize`, then the `notifications/initialized` notification. Idempotent.
  Future<void> connect() async {
    if (_initialized) return;
    await _transport.start();
    if (isClosed) throw const McpCancelledException();
    _subscription = _transport.messages.listen(
      _onMessage,
      onError: _onStreamError,
      onDone: _markClosed,
    );
    final initResult = await _request('initialize', {
      'protocolVersion': kMcpProtocolVersion,
      'capabilities': <String, Object?>{},
      'clientInfo': {'name': 'AetherLink', 'version': '1.0.0'},
    });
    // 后续请求的 MCP-Protocol-Version 头必须携带服务端协商出的版本。
    final negotiated = initResult['protocolVersion'];
    _transport.setProtocolVersion(
      negotiated is String && negotiated.isNotEmpty
          ? negotiated
          : kMcpProtocolVersion,
    );
    await _transport.send({
      'jsonrpc': '2.0',
      'method': 'notifications/initialized',
    });
    _initialized = true;
  }

  /// Lists the server's tools (`tools/list`, following `nextCursor` pages),
  /// mapping each into the shared [McpToolDefinition]. [serverName] is woven
  /// into a function-call-safe exposed name (web `buildFunctionCallToolName`);
  /// the original wire name is preserved for dispatch.
  Future<List<McpDiscoveredTool>> listTools(String serverName) async {
    final out = <McpDiscoveredTool>[];
    final seen = <String>{};
    String? cursor;
    for (var page = 0; page < _kMaxToolListPages; page++) {
      final result = await _request(
        'tools/list',
        cursor == null ? null : {'cursor': cursor},
      );
      final tools = result['tools'];
      if (tools is! List) {
        throw const McpRpcException('tools/list 缺少有效的工具数组');
      }
      for (final raw in tools) {
        if (raw is! Map) continue;
        final name = raw['name'];
        if (name is! String || name.trim().isEmpty || !seen.add(name)) continue;
        final schema = raw['inputSchema'];
        out.add(
          McpDiscoveredTool(
            toolName: name,
            definition: McpToolDefinition(
              name: buildFunctionCallToolName(serverName, name),
              description: (raw['description'] as String?) ?? '',
              inputSchema: schema is Map
                  ? schema.map((k, v) => MapEntry('$k', v))
                  : const <String, Object?>{},
            ),
          ),
        );
      }
      final next = result['nextCursor'];
      if (next is! String || next.isEmpty) break;
      cursor = next;
    }
    return out;
  }

  /// Calls a tool (`tools/call`) and flattens its content blocks into the shared
  /// [McpToolResult] the chat loop feeds back to the model (web
  /// `MCPCallToolResponse` → text). [timeout] overrides the per-request budget.
  /// When [cancelSignal] completes first, the server is told to stop
  /// (`notifications/cancelled`) and the call fails at once with
  /// [McpCancelledException] instead of waiting out the timeout.
  Future<McpToolResult> callTool(
    String toolName,
    Map<String, Object?> arguments, {
    Duration? timeout,
    Future<void>? cancelSignal,
  }) async {
    final result = await _request(
      'tools/call',
      {'name': toolName, 'arguments': arguments},
      timeout,
      cancelSignal,
    );
    final content = result['content'];
    final isError = result['isError'] == true;
    final buffer = <String>[];
    if (content is List) {
      for (final block in content) {
        if (block is! Map) continue;
        final type = block['type'];
        if (type == 'text') {
          final text = block['text'];
          if (text is String) buffer.add(text);
        } else if (type == 'resource') {
          final resource = block['resource'];
          if (resource is Map && resource['text'] is String) {
            buffer.add(resource['text'] as String);
          } else {
            buffer.add('[资源] ${resource is Map ? resource['uri'] ?? '' : ''}');
          }
        } else if (type == 'image') {
          buffer.add('[图片] ${block['mimeType'] ?? ''}');
        }
      }
    }
    return McpToolResult(buffer.join('\n'), isError: isError);
  }

  /// Closes the underlying transport and fails any in-flight requests.
  Future<void> close() async {
    await _subscription?.cancel();
    _subscription = null;
    _markClosed();
    await _transport.close();
  }

  Future<Map<String, Object?>> _request(
    String method, [
    Map<String, Object?>? params,
    Duration? timeout,
    Future<void>? cancelSignal,
  ]) {
    if (isClosed) {
      return Future.error(const McpTransportException('连接已关闭'));
    }
    final id = _nextId++;
    final completer = Completer<Map<String, Object?>>();
    _pending[id] = completer;
    if (cancelSignal != null) {
      unawaited(cancelSignal.then((_) => _cancel(id), onError: (Object _) {}));
    }

    final envelope = <String, Object?>{
      'jsonrpc': '2.0',
      'id': id,
      'method': method,
      if (params != null) 'params': params,
    };

    // Fire the send; for Streamable HTTP the reply is read inside `send` and
    // pushed onto the message stream before `send` completes, so the completer
    // is usually already done. Route send failures to the completer.
    unawaited(
      _transport.send(envelope).catchError((Object error, StackTrace stack) {
        final pending = _pending.remove(id);
        if (pending != null && !pending.isCompleted) {
          pending.completeError(error, stack);
        }
      }),
    );

    return completer.future.timeout(
      timeout ?? _requestTimeout,
      onTimeout: () {
        _pending.remove(id);
        throw McpRpcException('请求超时: $method');
      },
    );
  }

  /// Abandons the in-flight request [id]; a no-op once it has settled.
  void _cancel(int id) {
    final pending = _pending.remove(id);
    if (pending == null || pending.isCompleted) return;
    pending.completeError(const McpCancelledException());
    unawaited(
      _transport
          .send({
            'jsonrpc': '2.0',
            'method': 'notifications/cancelled',
            'params': {'requestId': id, 'reason': '用户取消'},
          })
          .catchError((Object _) {}),
    );
  }

  void _onMessage(Map<String, Object?> message) {
    // 带 method 的是服务端发起的请求/通知。必须先分流：它的 id 属于服务端
    // 的编号空间，可能和我们在途请求的 id 撞号，不能当成响应消费。
    final method = message['method'];
    if (method is String) {
      _onServerMessage(method, message['id']);
      return;
    }
    final id = message['id'];
    if (id is! int) return;
    final completer = _pending.remove(id);
    if (completer == null || completer.isCompleted) return;

    final error = message['error'];
    if (error is Map) {
      completer.completeError(
        McpRpcException(
          (error['message'] as String?) ?? '未知错误',
          code: error['code'] is int ? error['code'] as int : null,
        ),
      );
      return;
    }
    final result = message['result'];
    completer.complete(
      result is Map
          ? result.map((k, v) => MapEntry('$k', v))
          : const <String, Object?>{},
    );
  }

  /// 服务端请求必须有应答：`ping` 回空结果（否则严格的服务端会判定客户端
  /// 失联而断开），其余能力我们没声明，回 Method not found。通知无需应答。
  void _onServerMessage(String method, Object? id) {
    if (id == null) {
      if (method == 'notifications/tools/list_changed') onToolsChanged?.call();
      return;
    }
    final reply = <String, Object?>{
      'jsonrpc': '2.0',
      'id': id,
      if (method == 'ping')
        'result': <String, Object?>{}
      else
        'error': {'code': -32601, 'message': 'Method not found: $method'},
    };
    unawaited(_transport.send(reply).catchError((Object _) {}));
  }

  void _onStreamError(Object error, StackTrace stackTrace) {
    _closeError = error;
    _failPending(error, stackTrace);
  }

  void _markClosed() {
    _failPending(_closeError ?? const McpTransportException('连接已关闭'));
    if (!_closed.isCompleted) _closed.complete();
  }

  void _failPending(Object error, [StackTrace? stackTrace]) {
    final pending = _pending.values.toList();
    _pending.clear();
    for (final completer in pending) {
      if (!completer.isCompleted) completer.completeError(error, stackTrace);
    }
  }
}
