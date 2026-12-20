import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/shared/mcp_client/mcp_client.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_discovered_tool.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_exceptions.dart';
import 'package:aetherlink_flutter/shared/mcp_client/transport/mcp_transport.dart';

/// A scripted [McpTransport]: records sent messages and, for each request (a
/// message carrying an `id`), echoes back whatever [responder] returns — a
/// `{'result': ...}` or `{'error': ...}` fragment — on the message stream.
/// Returning `null` leaves the request unanswered (to exercise timeouts).
class _ScriptedTransport implements McpTransport {
  _ScriptedTransport(this.responder);

  final Map<String, Object?>? Function(Map<String, Object?> request) responder;
  final _controller = StreamController<Map<String, Object?>>.broadcast();
  final sent = <Map<String, Object?>>[];
  bool started = false;
  bool closed = false;
  String? protocolVersion;

  @override
  Stream<Map<String, Object?>> get messages => _controller.stream;

  @override
  Future<void> start() async => started = true;

  @override
  Future<void> send(Map<String, Object?> message) async {
    sent.add(message);
    final id = message['id'];
    if (id == null) return; // notification — no reply
    final fragment = responder(message);
    if (fragment != null) {
      _controller.add({'jsonrpc': '2.0', 'id': id, ...fragment});
    }
  }

  /// Delivers a server-initiated [message] (request or notification).
  void push(Map<String, Object?> message) => _controller.add(message);

  @override
  void setProtocolVersion(String version) => protocolVersion = version;

  @override
  Future<void> close() async {
    closed = true;
    await _controller.close();
  }
}

Map<String, Object?>? _okResponder(Map<String, Object?> request) {
  switch (request['method']) {
    case 'initialize':
      return {
        'result': {'protocolVersion': kMcpProtocolVersion},
      };
    case 'tools/list':
      return {
        'result': {
          'tools': [
            {
              'name': 'do-thing',
              'description': 'does a thing',
              'inputSchema': {'type': 'object'},
            },
            {'name': ''}, // skipped: empty name
            'not-a-map', // skipped: not a map
          ],
        },
      };
    case 'tools/call':
      return {
        'result': {
          'content': [
            {'type': 'text', 'text': 'line 1'},
            {'type': 'text', 'text': 'line 2'},
            {'type': 'image', 'mimeType': 'image/png'},
          ],
        },
      };
    default:
      return {'result': <String, Object?>{}};
  }
}

void main() {
  group('McpClient', () {
    test('connect runs the initialize handshake and is idempotent', () async {
      final transport = _ScriptedTransport(_okResponder);
      final client = McpClient(transport: transport);

      await client.connect();
      await client.connect();

      expect(transport.started, isTrue);
      final methods = transport.sent.map((m) => m['method']).toList();
      expect(methods, ['initialize', 'notifications/initialized']);
      // 握手后把服务端协商出的版本回写给传输层。
      expect(transport.protocolVersion, kMcpProtocolVersion);
    });

    test('connect 采用服务端协商出的旧版本', () async {
      final transport = _ScriptedTransport((request) {
        if (request['method'] == 'initialize') {
          return {
            'result': {'protocolVersion': '2024-11-05'},
          };
        }
        return {'result': <String, Object?>{}};
      });
      final client = McpClient(transport: transport);

      await client.connect();

      expect(transport.protocolVersion, '2024-11-05');
    });

    test(
      'listTools maps + prefixes names and drops malformed entries',
      () async {
        final transport = _ScriptedTransport(_okResponder);
        final client = McpClient(transport: transport);
        await client.connect();

        final tools = await client.listTools('my-server');

        expect(tools, hasLength(1));
        expect(tools.single.toolName, 'do-thing');
        expect(tools.single.definition.name, 'my_serv-do_thing');
        expect(tools.single.definition.description, 'does a thing');
        expect(tools.single.definition.inputSchema, {'type': 'object'});
      },
    );

    test('callTool flattens content blocks to text', () async {
      final transport = _ScriptedTransport(_okResponder);
      final client = McpClient(transport: transport);
      await client.connect();

      final result = await client.callTool('do-thing', {'x': 1});

      expect(result.isError, isFalse);
      expect(result.text, 'line 1\nline 2\n[图片] image/png');
      final call = transport.sent.last;
      expect(call['method'], 'tools/call');
      expect((call['params']! as Map)['name'], 'do-thing');
    });

    test('callTool surfaces isError from the server', () async {
      final transport = _ScriptedTransport((request) {
        if (request['method'] == 'initialize') {
          return {'result': <String, Object?>{}};
        }
        return {
          'result': {
            'isError': true,
            'content': [
              {'type': 'text', 'text': 'boom'},
            ],
          },
        };
      });
      final client = McpClient(transport: transport);
      await client.connect();

      final result = await client.callTool('do-thing', const {});

      expect(result.isError, isTrue);
      expect(result.text, 'boom');
    });

    test('a JSON-RPC error response throws McpRpcException', () async {
      final transport = _ScriptedTransport((request) {
        if (request['method'] == 'initialize') {
          return {'result': <String, Object?>{}};
        }
        return {
          'error': {'code': -32601, 'message': 'Method not found'},
        };
      });
      final client = McpClient(transport: transport);
      await client.connect();

      expect(
        () => client.listTools('s'),
        throwsA(
          isA<McpRpcException>()
              .having((e) => e.code, 'code', -32601)
              .having((e) => e.message, 'message', 'Method not found'),
        ),
      );
    });

    test('an unanswered request times out', () async {
      final transport = _ScriptedTransport((request) {
        if (request['method'] == 'initialize') {
          return {'result': <String, Object?>{}};
        }
        return null; // never answered
      });
      final client = McpClient(transport: transport);
      await client.connect();

      await expectLater(
        client.callTool(
          'do-thing',
          const {},
          timeout: const Duration(milliseconds: 50),
        ),
        throwsA(isA<McpRpcException>()),
      );
    });
  });

  group('McpClient 服务端发起的消息', () {
    test('ping 请求得到空结果应答，其余请求回 Method not found', () async {
      final transport = _ScriptedTransport(_okResponder);
      final client = McpClient(transport: transport);
      await client.connect();

      transport
        ..push({'jsonrpc': '2.0', 'id': 'srv-1', 'method': 'ping'})
        ..push({'jsonrpc': '2.0', 'id': 'srv-2', 'method': 'roots/list'})
        ..push({'jsonrpc': '2.0', 'method': 'notifications/progress'});
      await pumpEventQueue();

      final replies = transport.sent.where((m) => m['method'] == null).toList();
      expect(replies, hasLength(2));
      expect(replies[0], {
        'jsonrpc': '2.0',
        'id': 'srv-1',
        'result': <String, Object?>{},
      });
      expect(replies[1]['id'], 'srv-2');
      expect((replies[1]['error']! as Map)['code'], -32601);
    });

    test('与在途请求撞号的服务端请求不会被当成响应消费', () async {
      late _ScriptedTransport transport;
      transport = _ScriptedTransport((request) {
        if (request['method'] == 'initialize') {
          return {'result': <String, Object?>{}};
        }
        // 客户端对 ping 的应答也会经过这里，不再触发新的 ping。
        if (request['method'] != 'tools/call') return null;
        // 真正的响应到达之前，服务端先发来一个同 id 的 ping。
        transport.push({'jsonrpc': '2.0', 'id': request['id'], 'method': 'ping'});
        return {
          'result': {
            'content': [
              {'type': 'text', 'text': 'real answer'},
            ],
          },
        };
      });
      final client = McpClient(transport: transport);
      await client.connect();

      final result = await client.callTool('do-thing', const {});

      expect(result.text, 'real answer');
    });
  });

  group('McpClient 分页与断线', () {
    test('listTools 跟随 nextCursor 取完所有页', () async {
      final transport = _ScriptedTransport((request) {
        if (request['method'] != 'tools/list') {
          return {'result': <String, Object?>{}};
        }
        final cursor = (request['params'] as Map?)?['cursor'];
        return {
          'result': {
            'tools': [
              {'name': cursor == null ? 'first' : 'second'},
            ],
            if (cursor == null) 'nextCursor': 'page-2',
          },
        };
      });
      final client = McpClient(transport: transport);
      await client.connect();

      final tools = await client.listTools('srv');

      expect(tools.map((t) => t.toolName), ['first', 'second']);
    });

    test('传输层关流后 closed 完成，后续请求立即失败', () async {
      final transport = _ScriptedTransport(_okResponder);
      final client = McpClient(transport: transport);
      await client.connect();
      expect(client.isClosed, isFalse);

      await transport.close();
      await client.closed;

      expect(client.isClosed, isTrue);
      await expectLater(
        client.listTools('srv'),
        throwsA(isA<McpTransportException>()),
      );
    });
  });

  group('buildFunctionCallToolName', () {
    test('leaves a name that already contains the server slice untouched', () {
      // 'get_current_time' contains the 'time' slice, so no prefix is added.
      expect(
        buildFunctionCallToolName('time', 'get_current_time'),
        'get_current_time',
      );
    });

    test('prefixes a 7-char server slice and sanitizes separators', () {
      expect(
        buildFunctionCallToolName('my-server', 'do-thing'),
        'my_serv-do_thing',
      );
    });

    test('prepends tool- when the result would not start with a letter', () {
      expect(buildFunctionCallToolName('1srv', '9tool'), 'tool-1srv-9tool');
    });

    test('replaces disallowed characters and caps length at 63', () {
      final name = buildFunctionCallToolName('srv', 'a b/c!' * 20);
      expect(name.length, lessThanOrEqualTo(63));
      expect(RegExp(r'^[a-zA-Z][a-zA-Z0-9_-]*$').hasMatch(name), isTrue);
    });
  });
}
