import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';
import 'package:aetherlink_flutter/shared/mcp_client/connection/http_mcp_connector.dart';
import 'package:aetherlink_flutter/shared/mcp_client/connection/mcp_connection_manager.dart';
import 'package:aetherlink_flutter/shared/mcp_client/connection/mcp_connector.dart';
import 'package:aetherlink_flutter/shared/mcp_client/connection/mcp_server_runtime.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_client.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_exceptions.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_server_kind.dart';
import 'package:aetherlink_flutter/shared/mcp_client/transport/mcp_transport.dart';

/// A throwaway in-process MCP server speaking the Streamable HTTP transport
/// (single endpoint, one JSON reply per POST) — enough to exercise the real Dio
/// stack: handshake, `tools/list`, `tools/call`, and `Mcp-Session-Id` handling.
class _FakeStreamableServer {
  _FakeStreamableServer(this._server);

  final HttpServer _server;
  int initializeCount = 0;
  String? _session;
  int get port => _server.port;

  static Future<_FakeStreamableServer> start() async {
    final httpServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final server = _FakeStreamableServer(httpServer);
    httpServer.listen(server._handle);
    return server;
  }

  /// Forgets the current session, like a server restart would.
  void expireSession() => _session = null;

  Future<void> _handle(HttpRequest request) async {
    final body = await utf8.decoder.bind(request).join();
    final message = jsonDecode(body) as Map<String, Object?>;
    final method = message['method'];
    final id = message['id'];
    final response = request.response;

    if (method == 'initialize') {
      initializeCount++;
      _session = 'session-$initializeCount';
    } else if (request.headers.value('mcp-session-id') != _session) {
      response.statusCode = 404;
      await response.close();
      return;
    }
    response.headers.set('Mcp-Session-Id', _session!);

    if (id == null) {
      response.statusCode = 202; // notification ack
      await response.close();
      return;
    }

    Map<String, Object?> result;
    switch (method) {
      case 'initialize':
        result = {'protocolVersion': '2025-03-26'};
      case 'tools/list':
        result = {
          'tools': [
            {
              'name': 'echo',
              'description': 'echoes input',
              'inputSchema': {'type': 'object'},
            },
            {
              'name': 'hidden',
              'description': 'should be filtered',
              'inputSchema': {'type': 'object'},
            },
          ],
        };
      case 'tools/call':
        final params = message['params']! as Map;
        final args = params['arguments'] as Map?;
        result = {
          'content': [
            {'type': 'text', 'text': 'echo: ${args?['value']}'},
          ],
        };
      default:
        result = <String, Object?>{};
    }

    response.headers.contentType = ContentType('application', 'json');
    response.write(jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result}));
    await response.close();
  }

  Future<void> stop() => _server.close(force: true);
}

/// An in-memory server reached through [_FakeConnector]: answers the
/// handshake, `tools/list` and `tools/call`, and can be made to fail or drop.
class _FakeTransport implements McpTransport {
  final _controller = StreamController<Map<String, Object?>>.broadcast();
  bool isClosed = false;
  bool failNextRequest = false;
  bool isMute = false;
  int listRequests = 0;
  List<String> toolNames = ['tool'];

  void replyToList() => push({
    'jsonrpc': '2.0',
    'id': sent.lastWhere((m) => m['method'] == 'tools/list')['id'],
    'result': {
      'tools': [
        for (final name in toolNames) {'name': name},
      ],
    },
  });
  final sent = <Map<String, Object?>>[];

  /// Delivers a server-initiated [message].
  void push(Map<String, Object?> message) => _controller.add(message);

  @override
  Stream<Map<String, Object?>> get messages => _controller.stream;

  @override
  Future<void> start() async {}

  @override
  void setProtocolVersion(String version) {}

  @override
  Future<void> send(Map<String, Object?> message) async {
    sent.add(message);
    final id = message['id'];
    if (id == null) return;
    if (failNextRequest) {
      failNextRequest = false;
      throw const McpTransportException('boom');
    }
    if (message['method'] == 'tools/list') listRequests++;
    if (isMute && message['method'] != 'initialize') return;
    final result = switch (message['method']) {
      'tools/list' => {
        'tools': [
          for (final name in toolNames) {'name': name},
        ],
      },
      'tools/call' => {
        'content': [
          {'type': 'text', 'text': 'ok'},
        ],
      },
      _ => <String, Object?>{},
    };
    _controller.add({'jsonrpc': '2.0', 'id': id, 'result': result});
  }

  /// The connection dies on its own (process killed, stream cut).
  void drop() {
    _controller
      ..addError(const McpTransportException('gone'))
      ..close();
  }

  @override
  Future<void> close() async {
    isClosed = true;
    if (!_controller.isClosed) await _controller.close();
  }
}

class _FakeConnector implements CancellableMcpConnector {
  _FakeConnector({this.connectsEagerly = true});

  final transports = <_FakeTransport>[];
  bool muteDiscovery = false;

  @override
  final bool connectsEagerly;

  @override
  bool supports(McpServer server) => server.isStdio;

  @override
  Future<McpClient> connect(
    McpServer server, {
    required void Function(String line) onLog,
    Future<void>? cancelSignal,
  }) {
    final transport = _FakeTransport()..isMute = muteDiscovery;
    transports.add(transport);
    onLog('launch #${transports.length}');
    return connectOrClose(
      McpClient(transport: transport),
      cancelSignal: cancelSignal,
    );
  }
}

class _FailingConnector implements McpConnector {
  int attempts = 0;

  @override
  bool get connectsEagerly => true;

  @override
  bool supports(McpServer server) => server.isStdio;

  @override
  Future<McpClient> connect(
    McpServer server, {
    required void Function(String line) onLog,
  }) async {
    attempts++;
    throw const McpTransportException('cannot start');
  }
}

class _FailingHttpConnector implements McpConnector {
  @override
  bool get connectsEagerly => false;

  @override
  bool supports(McpServer server) => server.isHttp;

  @override
  Future<McpClient> connect(
    McpServer server, {
    required void Function(String line) onLog,
  }) async => throw const McpTransportException('unreachable');
}

void main() {
  group('HTTP（真实 Dio + 本地假服务器）', () {
    late _FakeStreamableServer server;
    late McpConnectionManager manager;

    setUp(() async {
      server = await _FakeStreamableServer.start();
      final dio = buildMcpDio();
      manager = McpConnectionManager(
        connectors: [HttpMcpConnector(dio: () => dio)],
      );
    });

    tearDown(() async {
      await manager.dispose();
      await server.stop();
    });

    McpServer serverConfig() => McpServer(
      id: 'srv-1',
      name: 'echo-server',
      type: McpServerType.streamableHttp,
      isActive: true,
      baseUrl: 'http://localhost:${server.port}/mcp',
      disabledTools: const ['hidden'],
      timeout: 10,
    );

    test('listTools discovers tools and honours disabledTools', () async {
      final tools = await manager.listTools(serverConfig());

      expect(tools, hasLength(1));
      expect(tools.single.toolName, 'echo');
      expect(tools.single.definition.name, 'echo_se-echo');
    });

    test('callTool round-trips arguments and result over real Dio', () async {
      final result = await manager.callTool(serverConfig(), 'echo', const {
        'value': 42,
      });

      expect(result.isError, isFalse);
      expect(result.text, 'echo: 42');
    });

    test('the connection is cached across calls (one handshake)', () async {
      await manager.listTools(serverConfig());
      await manager.callTool(serverConfig(), 'echo', const {'value': 1});

      expect(server.initializeCount, 1);
    });

    test('会话过期后自动重新握手并重试本次调用', () async {
      await manager.callTool(serverConfig(), 'echo', const {'value': 1});
      server.expireSession();

      final result = await manager.callTool(serverConfig(), 'echo', const {
        'value': 2,
      });

      expect(result.text, 'echo: 2');
      expect(server.initializeCount, 2);
    });

    test('会话过期重试前先恢复真实清单再复核授权', () async {
      final s = serverConfig();
      await manager.listTools(s);
      server.expireSession();
      var checks = 0;
      final result = await manager.callTool(
        s,
        'echo',
        {'value': 42},
        canCall: () {
          checks++;
          return manager.cachedTools(s)?.single.toolName == 'echo';
        },
      );
      expect(checks, 2);
      expect(result.text, 'echo: 42');
      expect(server.initializeCount, 2);
    });

    test('an unreachable server surfaces a transport error', () async {
      final dead = serverConfig().copyWith(baseUrl: 'http://localhost:1/mcp');

      await expectLater(
        manager.listTools(dead),
        throwsA(isA<McpTransportException>()),
      );
      expect(manager.stateOf(dead.id).status, McpServerStatus.error);
    });
  });

  test('旧 httpStream 经真实 SSE 发现并主动关闭时没有未处理的取消异常', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    late HttpResponse stream;
    server.listen((request) async {
      if (request.method == 'GET') {
        stream = request.response;
        stream.bufferOutput = false;
        stream.headers.contentType = ContentType('text', 'event-stream');
        stream.write('event: endpoint\ndata: /rpc\n\n');
        await stream.flush();
        return;
      }
      final msg = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
      if (msg['id'] != null) {
        final data = jsonEncode({
          'jsonrpc': '2.0',
          'id': msg['id'],
          'result': {
            if (msg['method'] == 'tools/list')
              'tools': [
                {'name': 'echo'},
              ],
          },
        });
        stream.write('event: message\ndata: $data\n\n');
        await stream.flush();
      }
      request.response.statusCode = 202;
      await request.response.close();
    });
    final dio = buildMcpDio();
    final pool = McpConnectionManager(
      connectors: [HttpMcpConnector(dio: () => dio)],
    );
    final cfg = McpServer(
      id: 'legacy',
      name: 'old',
      isActive: true,
      type: McpServerType.httpStream,
      baseUrl: 'http://127.0.0.1:${server.port}/sse',
    );
    expect((await pool.listTools(cfg)).single.toolName, 'echo');
    await pool.closeServer(cfg);
    await pool.dispose();
    dio.close(force: true);
    await pumpEventQueue();
  });

  group('连接生命周期', () {
    late _FakeConnector connector;
    late McpConnectionManager manager;

    setUp(() {
      connector = _FakeConnector();
      manager = McpConnectionManager(connectors: [connector]);
    });

    tearDown(() => manager.dispose());

    const config = McpServer(
      id: 'stdio-1',
      name: 'local',
      type: McpServerType.stdio,
      isActive: true,
      command: 'npx',
      args: ['-y', 'some-mcp'],
    );

    test('并发调用共用一次建连，状态为运行中并带日志', () async {
      await Future.wait([manager.listTools(config), manager.listTools(config)]);

      expect(connector.transports, hasLength(1));
      final state = manager.stateOf(config.id);
      expect(state.status, McpServerStatus.running);
      expect(state.logs, ['launch #1']);
    });

    test('本机日志保留进程原文，普通快照隐藏环境变量值，换配置清空旧日志', () async {
      final server = config.copyWith(env: const {'TOKEN': 'launch #1'});
      manager.setDesiredServers([server]);
      await manager.listTools(server);
      expect(manager.localLogOf(server.id).logs, ['launch #1']);
      expect(manager.stateOf(server.id).logs, ['***']);
      expect(manager.stateOf(server.id, includeLogs: false).logs, isEmpty);
      manager.setDesiredServers([config]);
      expect(manager.localLogOf(server.id).logs, isEmpty);
    });

    test('本机保留原始错误，连接状态和重试提示不回显凭据', () async {
      final pool = McpConnectionManager(connectors: [_FailingConnector()]);
      addTearDown(pool.dispose);
      final server = config.copyWith(env: const {'TOKEN': 'cannot start'});
      await pool.reconcile([server]);
      await pool.ensureStarted(server.id);
      expect(pool.localLogOf(server.id).error, 'cannot start');
      expect(pool.stateOf(server.id).error, '***');
      await expectLater(
        pool.listTools(server),
        throwsA(
          isA<McpTransportException>().having(
            (error) => error.message,
            'message',
            isNot(contains('cannot start')),
          ),
        ),
      );
    });

    test('连接意外断开：标错误并剔除，下次调用自动重连', () async {
      await manager.listTools(config);

      connector.transports.single.drop();
      await pumpEventQueue();

      final state = manager.stateOf(config.id);
      expect(state.status, McpServerStatus.error);
      expect(state.error, 'gone');

      await manager.listTools(config);
      expect(connector.transports, hasLength(2));
      expect(manager.stateOf(config.id).status, McpServerStatus.running);
    });

    test('连接参数变更后按新配置重连，旧连接被关闭', () async {
      await manager.listTools(config);

      await manager.listTools(config.copyWith(args: const ['-y', 'other-mcp']));

      expect(connector.transports, hasLength(2));
      expect(connector.transports.first.isClosed, isTrue);
    });

    test('只改名称等非连接参数不重连', () async {
      await manager.listTools(config);

      await manager.listTools(config.copyWith(name: 'renamed'));

      expect(connector.transports, hasLength(1));
    });

    test('listTools 遇到传输失败会在新连接上重试一次', () async {
      await manager.listTools(config);
      connector.transports.single.failNextRequest = true;

      final tools = await manager.listTools(config, refresh: true);

      expect(tools.single.toolName, 'tool');
      expect(connector.transports, hasLength(2));
    });

    test('callTool 遇到传输失败不重试（可能已执行），但下次调用会重连', () async {
      await manager.listTools(config);
      connector.transports.single.failNextRequest = true;

      await expectLater(
        manager.callTool(config, 'tool', const {}),
        throwsA(isA<McpTransportException>()),
      );
      expect(connector.transports, hasLength(1));
      expect(manager.stateOf(config.id).status, McpServerStatus.error);

      final result = await manager.callTool(config, 'tool', const {});
      expect(result.text, 'ok');
      expect(connector.transports, hasLength(2));
    });

    test('closeServer 关闭连接并置为已停止', () async {
      await manager.listTools(config);

      await manager.closeServer(config);

      expect(connector.transports.single.isClosed, isTrue);
      expect(manager.stateOf(config.id).status, McpServerStatus.stopped);
    });

    test('restartServer 重新拉起并清空旧日志', () async {
      await manager.listTools(config);

      await manager.restartServer(config);

      expect(connector.transports, hasLength(2));
      expect(manager.stateOf(config.id).logs, ['launch #2']);
    });

    test('没有 connector 支持的类型报错', () async {
      await expectLater(
        manager.listTools(config.copyWith(type: McpServerType.sse)),
        throwsA(isA<McpTransportException>()),
      );
    });
  });

  group('发现的开销', () {
    const config = McpServer(
      id: 'stdio-1',
      name: 'local',
      type: McpServerType.stdio,
      isActive: true,
      command: 'npx',
    );

    late _FakeConnector connector;
    late McpConnectionManager manager;

    setUp(() {
      connector = _FakeConnector();
      manager = McpConnectionManager(connectors: [connector]);
    });

    tearDown(() => manager.dispose());

    test('慢发现只等一次，主动刷新合并，清单不变不刷新目录', () async {
      connector.muteDiscovery = true;
      final cold = await manager.discoverTools([
        config,
        config,
      ], deadline: const Duration(milliseconds: 40));
      expect(cold, isEmpty);
      final pending = connector.transports.single;
      final next = await manager
          .discoverTools([config], deadline: const Duration(seconds: 10))
          .timeout(const Duration(seconds: 1));
      expect(next, isEmpty);
      final forced = manager.listTools(config, refresh: true);
      final probe = manager.probe(config, isolated: false);
      await pumpEventQueue();
      expect(pending.listRequests, 1);
      pending.replyToList();
      expect((await forced).single.toolName, 'tool');
      expect((await probe).tools.single.toolName, 'tool');
      final version = manager.catalogVersion(config.id);
      expect(version, greaterThan(0));
      pending.isMute = false;
      await Future.wait([
        for (var i = 0; i < 12; i++) manager.listTools(config, refresh: true),
      ]);
      expect(pending.listRequests, 2);
      expect(manager.catalogVersion(config.id), version);
      expect((await manager.discoverTools([config]))[config.id], hasLength(1));
      expect(pending.listRequests, 2);
    });

    test('同前缀工具跨档案和重建连接池保持映射，真实调用仍用原名', () async {
      final first = config.copyWith(name: 'github-personal');
      final second = first.copyWith(id: 'other', name: 'github-company');
      Set<String> persisted = {};
      McpConnectionManager create() => McpConnectionManager(
        connectors: [connector],
        readConflicts: () async => persisted,
        saveConflicts: (names) async {
          persisted = names;
        },
      );
      final pool = create();
      final old = (await pool.listTools(first)).single.definition.name;
      final version = pool.catalogVersion(first.id);
      final found = await pool.discoverTools([second, first]);
      final names = found.map(
        (id, tools) => MapEntry(id, tools.single.definition.name),
      );
      expect(names.values.toSet(), hasLength(2));
      expect(names.values, isNot(contains(old)));
      expect(pool.catalogVersion(first.id), greaterThan(version));
      for (final s in [first, second]) {
        final t = pool.cachedTools(s)!.single;
        expect(t.definition.name, names[s.id]);
        expect(t.definition.name, startsWith('$old--'));
        await pool.callTool(s, t.toolName, {'id': s.id});
      }
      for (final (i, t) in connector.transports.indexed) {
        final params = t.sent.last['params'] as Map;
        expect(params['name'], 'tool');
        expect(params['arguments'], {
          'id': [first.id, second.id][i],
        });
      }
      await pool.dispose();
      expect(persisted, {old});
      final restored = create();
      addTearDown(restored.dispose);
      for (final s in [second, first]) {
        expect(
          (await restored.listTools(s)).single.definition.name,
          names[s.id],
        );
      }
    });

    test('同一服务清洗、截断和内置名冲突均消歧，原始重复项只保留一次', () async {
      final pool = McpConnectionManager(
        connectors: [connector],
        reservedToolNames: {'local-reserved'},
      );
      addTearDown(pool.dispose);
      await pool.listTools(config);
      final long = 'x' * 80;
      connector.transports.single.toolNames = [
        'tool',
        'tool',
        'a-b',
        'a_b',
        'reserved',
        '${long}1',
        '${long}2',
      ];
      final result = await pool.listTools(config, refresh: true);
      final names = result.map((t) => t.definition.name).toSet();
      expect(result, hasLength(6));
      expect(names, hasLength(6));
      expect(names, contains('local-tool'));
      expect(names, isNot(contains('local-reserved')));
      for (final n in names) {
        expect(n, matches(RegExp(r'^[a-zA-Z][a-zA-Z0-9_-]{0,62}$')));
        expect(n, isNot(startsWith('mcp_')));
      }
    });

    for (final change in ['delete', 'disable', 'blockTool', 'rename']) {
      test('在途发现后$change：拒绝旧结果，不覆盖新清单或重新授权', () async {
        manager.setDesiredServers([config]);
        await manager.reconcile([config]);
        connector.muteDiscovery = true;
        final stale = manager.listTools(config);
        final rejected = expectLater(stale, throwsA(isA<Exception>()));
        await pumpEventQueue();
        final transport = connector.transports.single;
        final next = switch (change) {
          'delete' => null,
          'disable' => config.copyWith(isActive: false),
          'blockTool' => config.copyWith(disabledTools: ['tool']),
          _ => config.copyWith(name: 'renamed'),
        };
        final desired = [?next];
        manager.setDesiredServers(desired);
        transport.replyToList();
        await rejected;
        expect(manager.cachedTools(config), isNull);
        await expectLater(
          manager.callTool(config, 'tool', {}),
          throwsA(isA<McpTransportException>()),
        );
        await manager.reconcile(desired);
        if (next != null && next.isActive) {
          transport.isMute = false;
          final fresh = await manager.listTools(next);
          if (change == 'blockTool') {
            expect(fresh, isEmpty);
            await expectLater(
              manager.callTool(next, 'tool', {}),
              throwsA(isA<McpTransportException>()),
            );
          } else {
            expect(fresh.single.definition.name, 'renamed-tool');
          }
          expect(connector.transports, hasLength(1));
        }
        expect(
          transport.sent.where((m) => m['method'] == 'tools/call'),
          isEmpty,
        );
      });
    }

    test('工具列表每条连接只拉一次，refresh 才重新拉', () async {
      await manager.listTools(config);
      await manager.listTools(config);
      expect(connector.transports.single.listRequests, 1);

      await manager.listTools(config, refresh: true);
      expect(connector.transports.single.listRequests, 2);
    });

    test('缓存不绕过 disabledTools', () async {
      await manager.listTools(config);

      final tools = await manager.listTools(
        config.copyWith(disabledTools: const ['tool']),
      );

      expect(tools, isEmpty);
    });

    test('服务器改名后重新拉，暴露给模型的工具名跟着变', () async {
      final before = await manager.listTools(config);

      final after = await manager.listTools(config.copyWith(name: 'renamed'));

      expect(connector.transports.single.listRequests, 2);
      expect(
        after.single.definition.name,
        isNot(before.single.definition.name),
      );
    });

    test('服务端通知工具变更后缓存失效', () async {
      await manager.listTools(config);

      connector.transports.single.push({
        'jsonrpc': '2.0',
        'method': 'notifications/tools/list_changed',
      });
      await pumpEventQueue();
      await manager.listTools(config);

      expect(connector.transports.single.listRequests, 2);
    });

    test('重连后重新拉', () async {
      await manager.listTools(config);
      await manager.restartServer(config);

      await manager.listTools(config);

      expect(connector.transports.last.listRequests, 1);
    });

    test('discoverTools 并行发现，连不上的服务器不在结果里', () async {
      final mixed = McpConnectionManager(
        connectors: [connector, _FailingHttpConnector()],
      );
      addTearDown(mixed.dispose);
      final other = config.copyWith(id: 'stdio-2');
      const broken = McpServer(
        id: 'http-1',
        name: 'x',
        type: McpServerType.sse,
      );

      final found = await mixed.discoverTools([config, broken, other]);

      expect(found.keys, unorderedEquals(['stdio-1', 'stdio-2']));
      expect(found['stdio-1']!.single.toolName, 'tool');
      expect(mixed.stateOf('http-1').status, McpServerStatus.error);
    });

    test('discoverTools 超过时限的服务器本轮跳过，不拖住其它服务器', () async {
      await manager.listTools(config);
      final slow = config.copyWith(id: 'slow');
      await manager.listTools(slow);
      connector.transports.last.isMute = true;

      final watch = Stopwatch()..start();
      final found = await manager.discoverTools([
        config,
        slow.copyWith(name: 'renamed'),
      ], deadline: const Duration(milliseconds: 100));

      expect(found.keys, ['stdio-1']);
      expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
    });

    test('建连失败后冷却期内不再重试，过期后重试', () async {
      var now = DateTime(2026);
      final failing = _FailingConnector();
      final cooled = McpConnectionManager(
        connectors: [failing],
        reconnectCooldown: const Duration(seconds: 30),
        now: () => now,
      );
      addTearDown(cooled.dispose);

      await expectLater(cooled.listTools(config), throwsA(anything));
      await expectLater(
        cooled.listTools(config),
        throwsA(
          isA<McpTransportException>().having(
            (e) => e.message,
            'message',
            contains('cannot start'),
          ),
        ),
      );
      expect(failing.attempts, 1);

      now = now.add(const Duration(seconds: 31));
      await expectLater(cooled.listTools(config), throwsA(anything));
      expect(failing.attempts, 2);
    });

    test('改配置或手动重启会跳过冷却立即重试', () async {
      final failing = _FailingConnector();
      final cooled = McpConnectionManager(connectors: [failing]);
      addTearDown(cooled.dispose);
      await expectLater(cooled.listTools(config), throwsA(anything));

      await expectLater(
        cooled.listTools(config.copyWith(command: 'uvx')),
        throwsA(anything),
      );
      expect(failing.attempts, 2);

      await expectLater(cooled.restartServer(config), throwsA(anything));
      expect(failing.attempts, 3);
    });

    test('callTool 的取消信号：立即失败并通知服务端，连接保留', () async {
      await manager.listTools(config);
      final transport = connector.transports.single..isMute = true;
      final cancel = Completer<void>();

      final call = manager.callTool(
        config,
        'tool',
        const {},
        cancelSignal: cancel.future,
      );
      await pumpEventQueue();
      cancel.complete();

      await expectLater(call, throwsA(isA<McpCancelledException>()));
      final cancelled = transport.sent.last;
      expect(cancelled['method'], 'notifications/cancelled');
      expect(
        (cancelled['params']! as Map)['requestId'],
        transport.sent[transport.sent.length - 2]['id'],
      );
      expect(manager.stateOf(config.id).status, McpServerStatus.running);
      expect(transport.isClosed, isFalse);
    });
  });

  group('配置对账 reconcile', () {
    const config = McpServer(
      id: 'stdio-1',
      name: 'local',
      type: McpServerType.stdio,
      isActive: true,
      command: 'npx',
      args: ['-y', 'some-mcp'],
    );
    final disabled = config.copyWith(isActive: false);

    late _FakeConnector connector;
    late McpConnectionManager manager;

    setUp(() {
      connector = _FakeConnector();
      manager = McpConnectionManager(connectors: [connector]);
    });

    tearDown(() => manager.dispose());

    test('首次对账只记基线：上次会话留下的启用项不在启动时拉起', () async {
      await manager.reconcile([config]);

      expect(connector.transports, isEmpty);
      expect(manager.stateOf(config.id).status, McpServerStatus.stopped);
    });

    test('全局已启用时接入档案会补启动，并发接入和重复点击复用同一进程', () async {
      await manager.reconcile([config]);
      await Future.wait([
        manager.ensureStarted(config.id),
        manager.ensureStarted(config.id),
      ]);
      await manager.ensureStarted(config.id);
      expect(connector.transports, hasLength(1));
      expect(connector.transports.single.isClosed, isFalse);
      expect(manager.stateOf(config.id).status, McpServerStatus.running);

      await manager.closeServer(config);
      await manager.ensureStarted(config.id);
      expect(connector.transports, hasLength(2));
      expect(manager.stateOf(config.id).status, McpServerStatus.running);
    });

    test('迟到的启动请求不拉起已停用或已删除的服务器', () async {
      await manager.reconcile([config]);
      await manager.reconcile([disabled]);
      await manager.ensureStarted(config.id);
      await manager.reconcile(const []);
      await manager.ensureStarted(config.id);
      expect(connector.transports, isEmpty);
    });

    test('用户主动重试跳过自动重连冷却并保留错误原因', () async {
      final failed = _FailingConnector();
      final pool = McpConnectionManager(connectors: [failed]);
      addTearDown(pool.dispose);
      await pool.reconcile([config]);
      await pool.ensureStarted(config.id);
      await pool.ensureStarted(config.id);
      expect(failed.attempts, 2);
      expect(pool.stateOf(config.id).error, 'cannot start');
    });

    test('启用即拉起，停用即关闭', () async {
      await manager.reconcile([disabled]);

      await manager.reconcile([config]);
      expect(connector.transports, hasLength(1));
      expect(manager.stateOf(config.id).status, McpServerStatus.running);

      await manager.reconcile([disabled]);
      expect(connector.transports.single.isClosed, isTrue);
      expect(manager.stateOf(config.id).status, McpServerStatus.stopped);
    });

    test('新增时就已启用的服务器不立即拉起，首次使用时再连', () async {
      await manager.reconcile(const []);

      await manager.reconcile([config]);
      expect(connector.transports, isEmpty);

      await manager.listTools(config);
      expect(connector.transports, hasLength(1));
    });

    test('取消隔离测试关闭临时传输，不关闭正在使用的正式连接', () async {
      await manager.reconcile([config]);
      await manager.listTools(config);
      connector.muteDiscovery = true;
      final cancel = Completer<void>();
      final pending = manager.probe(
        config,
        isolated: true,
        cancelSignal: cancel.future,
      );
      await pumpEventQueue();
      expect(connector.transports.last.listRequests, 1);
      cancel.complete();
      await expectLater(pending, throwsA(isA<McpCancelledException>()));
      expect(connector.transports.last.isClosed, isTrue);
      expect(connector.transports.first.isClosed, isFalse);
      expect((await manager.callTool(config, 'tool', {})).text, 'ok');
    });

    test('停用目标禁止重启，隔离验证后临时连接关闭', () async {
      await manager.reconcile([disabled]);
      await expectLater(
        manager.restartServer(disabled),
        throwsA(isA<McpTransportException>()),
      );
      final result = await manager.probe(disabled, isolated: true);
      expect(result.tools, hasLength(1));
      expect(connector.transports.single.isClosed, isTrue);
      expect(manager.stateOf(config.id).status, McpServerStatus.stopped);
      expect(manager.cachedTools(disabled), isNull);
    });

    test('草稿验证不影响同 ID 的正式连接，提交停用后旧路由立即失效', () async {
      await manager.reconcile([config]);
      await manager.listTools(config);
      final draft = config.copyWith(command: 'another');
      await manager.probe(draft, isolated: true);
      expect(connector.transports.first.isClosed, isFalse);
      expect(connector.transports.last.isClosed, isTrue);
      expect(manager.cachedTools(config), hasLength(1));
      manager.setDesiredServers([disabled]);
      expect(manager.cachedTools(config), isNull);
      await expectLater(
        manager.callTool(config, 'tool', {}),
        throwsA(isA<McpTransportException>()),
      );
      await manager.reconcile([disabled]);
      expect(connector.transports.first.isClosed, isTrue);
    });

    test('启用中改了连接参数：旧连接关闭，下次使用按新配置连；只改名称不动', () async {
      await manager.reconcile([disabled]);
      await manager.reconcile([config]);

      await manager.reconcile([config.copyWith(name: 'renamed')]);
      expect(connector.transports.single.isClosed, isFalse);

      final changed = config.copyWith(args: const ['-y', 'other-mcp']);
      await manager.reconcile([changed]);
      expect(connector.transports.single.isClosed, isTrue);
      expect(manager.stateOf(config.id).status, McpServerStatus.stopped);

      await manager.listTools(changed);
      expect(connector.transports, hasLength(2));
    });

    test('拉起失败不抛出，错误记在状态里', () async {
      final failing = McpConnectionManager(connectors: [_FailingConnector()]);
      addTearDown(failing.dispose);
      await failing.reconcile([disabled]);

      await failing.reconcile([config]);

      final state = failing.stateOf(config.id);
      expect(state.status, McpServerStatus.error);
      expect(state.error, 'cannot start');
    });

    test('按需连接的传输启用时不建连，停用时照样关闭', () async {
      final lazy = _FakeConnector(connectsEagerly: false);
      final lazyManager = McpConnectionManager(connectors: [lazy]);
      addTearDown(lazyManager.dispose);
      await lazyManager.reconcile([disabled]);

      await lazyManager.reconcile([config]);
      await lazyManager.ensureStarted(config.id);
      expect(lazy.transports, isEmpty);

      await lazyManager.listTools(config);
      await lazyManager.reconcile([disabled]);
      expect(lazy.transports.single.isClosed, isTrue);
    });
  });

  test('McpServerKind 分类', () {
    McpServer of(McpServerType type) =>
        McpServer(id: 'x', name: 'x', type: type);

    expect(of(McpServerType.sse).isHttp, isTrue);
    expect(of(McpServerType.streamableHttp).isHttp, isTrue);
    expect(of(McpServerType.httpStream).isHttp, isTrue);
    expect(of(McpServerType.stdio).isStdio, isTrue);
    expect(of(McpServerType.stdio).isExternal, isTrue);
    expect(of(McpServerType.inMemory).isExternal, isFalse);
    expect(of(McpServerType.sse).requestTimeout, const Duration(seconds: 60));
    expect(
      of(McpServerType.sse).copyWith(timeout: 5).requestTimeout,
      const Duration(seconds: 5),
    );
  });
}
