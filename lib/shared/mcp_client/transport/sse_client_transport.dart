import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import 'package:aetherlink_flutter/core/network/sse_decoder.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_exceptions.dart';
import 'package:aetherlink_flutter/shared/mcp_client/transport/http_transport_support.dart';
import 'package:aetherlink_flutter/shared/mcp_client/transport/mcp_transport.dart';

/// Legacy HTTP+SSE transport (web `SSEClientTransport`): a long-lived GET stream
/// carries server→client messages. The first event is `endpoint`, whose data is
/// the URL to POST client→server messages to (often a relative path with a
/// session query). JSON-RPC responses then arrive as `message` events on the
/// GET stream and are correlated by id in `McpClient`.
class SseClientTransport implements McpTransport {
  SseClientTransport({
    required Dio dio,
    required Uri url,
    Map<String, String>? headers,
  }) : _dio = dio,
       _url = url,
       _headers = headers;

  final Dio _dio;
  final Uri _url;
  final Map<String, String>? _headers;

  final _controller = StreamController<Map<String, Object?>>.broadcast();
  final _endpointReady = Completer<void>();
  final _cancel = CancelToken();
  StreamSubscription<SseEvent>? _subscription;
  Uri? _endpoint;
  String? _protocolVersion;

  @override
  Stream<Map<String, Object?>> get messages => _controller.stream;

  @override
  void setProtocolVersion(String version) => _protocolVersion = version;

  @override
  Future<void> start() async {
    final Response<ResponseBody> response;
    try {
      response = await _dio.getUri<ResponseBody>(
        _url,
        options: Options(
          responseType: ResponseType.stream,
          // The SSE stream is long-lived; no idle-receive timeout.
          receiveTimeout: Duration.zero,
          headers: {
            ...withMcpProtocolVersion(_headers, _protocolVersion),
            'Accept': 'text/event-stream',
          },
        ),
        cancelToken: _cancel,
      );
    } on DioException catch (error) {
      throw McpTransportException(error.message ?? '$error');
    }

    final body = response.data;
    if (body == null) {
      throw const McpTransportException('SSE 连接未返回数据流');
    }

    _subscription = decodeSse(body.stream).listen(
      _onEvent,
      onError: _onStreamError,
      onDone: () {
        if (!_endpointReady.isCompleted) {
          _endpointReady.completeError(
            const McpTransportException('SSE 流在握手前关闭'),
          );
        }
        if (!_controller.isClosed) {
          _controller.addError(const McpTransportException('SSE 连接已断开'));
          _controller.close();
        }
      },
    );

    await _endpointReady.future.timeout(
      const Duration(seconds: 10),
      onTimeout: () =>
          throw const McpTransportException('等待 SSE endpoint 事件超时'),
    );
  }

  @override
  Future<void> send(Map<String, Object?> message) async {
    await _endpointReady.future;
    final endpoint = _endpoint;
    if (endpoint == null) {
      throw const McpTransportException('SSE endpoint 未就绪');
    }
    try {
      await _dio.postUri<void>(
        endpoint,
        data: jsonEncode(message),
        options: Options(
          validateStatus: (status) => status != null && status < 400,
          headers: {
            ...withMcpProtocolVersion(_headers, _protocolVersion),
            'Content-Type': 'application/json',
          },
        ),
      );
    } on DioException catch (error) {
      throw McpTransportException(error.message ?? '$error');
    }
  }

  @override
  Future<void> close() async {
    _cancel.cancel('closed');
    await _subscription?.cancel();
    if (!_controller.isClosed) await _controller.close();
  }

  void _onEvent(SseEvent event) {
    if (event.event == 'endpoint') {
      final raw = event.data.trim();
      _endpoint = raw.isEmpty ? _url : _url.resolve(raw);
      if (!_endpointReady.isCompleted) _endpointReady.complete();
      return;
    }
    if (_controller.isClosed) return;
    try {
      decodeJsonRpcPayload(event.data).forEach(_controller.add);
    } on FormatException {
      // Keep-alive comment or non-JSON frame — ignore.
    }
  }

  void _onStreamError(Object error, StackTrace stackTrace) {
    if (!_endpointReady.isCompleted) {
      _endpointReady.completeError(error, stackTrace);
    }
    if (_controller.isClosed) return;
    // 长连接中断即整条通道报废：带原因报错并关流，让上层剔除后重连。
    _controller.addError(
      McpTransportException(
        'SSE 连接中断: ${error is DioException ? error.message ?? error : error}',
      ),
      stackTrace,
    );
    _controller.close();
  }
}
