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
          {'name': 'tool'},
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

    test('an unreachable server surfaces a transport error', () async {
      final dead = serverConfig().copyWith(baseUrl: 'http://localhost:1/mcp');

      await expectLater(
        manager.listTools(dead),
        throwsA(isA<McpTransportException>()),
      );
      expect(manager.stateOf(dead.id).status, McpServerStatus.error);
    });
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
