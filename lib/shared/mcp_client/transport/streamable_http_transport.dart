import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import 'package:aetherlink_flutter/core/network/sse_decoder.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_exceptions.dart';
import 'package:aetherlink_flutter/shared/mcp_client/transport/http_transport_support.dart';
import 'package:aetherlink_flutter/shared/mcp_client/transport/mcp_transport.dart';

/// Streamable HTTP transport (web `StreamableHTTPClientTransport`): every
/// JSON-RPC message is an HTTP POST to a single endpoint. The server replies
/// either with `application/json` (one response) or `text/event-stream` (an SSE
/// stream that ends after delivering the response). A server-assigned
/// `Mcp-Session-Id` from the `initialize` reply is echoed on later requests.
class StreamableHttpTransport implements McpTransport {
  StreamableHttpTransport({
    required Dio dio,
    required Uri url,
    Map<String, String>? headers,
  }) : _dio = dio,
       _url = url,
       _headers = headers;

  final _cancel = CancelToken();
  final Dio _dio;
  final Uri _url;
  final Map<String, String>? _headers;

  final _controller = StreamController<Map<String, Object?>>.broadcast();
  String? _sessionId;
  String? _protocolVersion;

  @override
  Stream<Map<String, Object?>> get messages => _controller.stream;

  @override
  void setProtocolVersion(String version) => _protocolVersion = version;

  @override
  Future<void> start() async {}

  @override
  Future<void> send(Map<String, Object?> message) async {
    final sentSessionId = _sessionId;
    final Response<ResponseBody> response;
    try {
      response = await _dio.postUri<ResponseBody>(
        _url,
        data: jsonEncode(message),
        cancelToken: _cancel,
        options: Options(
          responseType: ResponseType.stream,
          validateStatus: (_) => true,
          headers: {
            ...withMcpProtocolVersion(_headers, _protocolVersion),
            'Content-Type': 'application/json',
            'Accept': 'application/json, text/event-stream',
            if (sentSessionId != null) 'Mcp-Session-Id': sentSessionId,
          },
        ),
      );
    } on DioException catch (error) {
      throw McpTransportException(error.message ?? '$error');
    }

    final sessionId = response.headers.value('mcp-session-id');
    if (sessionId != null && sessionId.isNotEmpty) _sessionId = sessionId;

    final status = response.statusCode ?? 0;
    final body = response.data;
    final contentType = (response.headers.value('content-type') ?? '')
        .toLowerCase();

    // Notifications / responses are acknowledged with 202 and an empty body.
    if (status == 202) {
      await _drain(body);
      return;
    }

    // 规范：带着会话 ID 的请求收到 404 即会话已被服务端回收，需重新 initialize。
    if (status == 404 && sentSessionId != null) {
      await _drain(body);
      throw const McpSessionExpiredException();
    }

    if (status < 200 || status >= 300) {
      final text = await _readAll(body);
      throw McpTransportException(
        'HTTP $status${text.isEmpty ? '' : ': ${_trim(text)}'}',
      );
    }

    try {
      if (contentType.contains('text/event-stream')) {
        if (body == null) return;
        await for (final event in decodeSse(body.stream)) {
          _emit(event.data);
        }
      } else {
        _emit(await _readAll(body));
      }
    } on FormatException {
      throw const McpTransportException('服务器返回了非 JSON 响应');
    }
  }

  @override
  Future<void> close() async {
    _cancel.cancel('closed');
    await _controller.close();
  }

  void _emit(String data) {
    if (_controller.isClosed) return;
    decodeJsonRpcPayload(data).forEach(_controller.add);
  }

  static Future<void> _drain(ResponseBody? body) async {
    if (body == null) return;
    await body.stream.drain<void>();
  }

  static Future<String> _readAll(ResponseBody? body) async {
    if (body == null) return '';
    final chunks = <int>[];
    await for (final chunk in body.stream) {
      chunks.addAll(chunk);
    }
    return utf8.decode(chunks, allowMalformed: true);
  }

  static String _trim(String text) =>
      text.length > 300 ? '${text.substring(0, 300)}…' : text;
}
