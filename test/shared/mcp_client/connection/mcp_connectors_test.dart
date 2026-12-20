import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';
import 'package:aetherlink_flutter/shared/mcp_client/connection/http_mcp_connector.dart';
import 'package:aetherlink_flutter/shared/mcp_client/connection/stdio_mcp_connector.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_exceptions.dart';
import 'package:aetherlink_flutter/shared/mcp_client/process/mcp_process.dart';

/// An in-memory child process that answers every JSON-RPC request with an
/// empty result — or stays silent when [isMute].
class _FakeProcess implements McpProcess {
  _FakeProcess({this.isMute = false});

  final bool isMute;
  final _out = StreamController<List<int>>();
  final err = StreamController<List<int>>();
  final _done = Completer<void>();
  bool isClosed = false;

  @override
  Stream<List<int>> get stdout => _out.stream;

  @override
  Stream<List<int>> get stderr => err.stream;

  @override
  Future<void> get done => _done.future;

  @override
  int? get exitCode => null;

  @override
  void write(List<int> data) {
    final message = jsonDecode(utf8.decode(data)) as Map<String, dynamic>;
    final id = message['id'];
    if (id == null || isMute) return;
    final reply = {'jsonrpc': '2.0', 'id': id, 'result': <String, Object?>{}};
    _out.add(utf8.encode('${jsonEncode(reply)}\n'));
  }

  @override
  Future<void> close() async {
    isClosed = true;
    if (!_done.isCompleted) _done.complete();
  }
}

class _FakeLauncher implements McpProcessLauncher {
  _FakeLauncher({required this.accepts, _FakeProcess? process})
    : process = process ?? _FakeProcess();

  final bool accepts;
  final _FakeProcess process;
  final launched = <McpServer>[];

  @override
  bool canLaunch(McpServer server) => accepts;

  @override
  Future<McpProcess> launch(McpServer server) async {
    launched.add(server);
    return process;
  }
}

const _stdio = McpServer(
  id: 's',
  name: 'local',
  type: McpServerType.stdio,
  command: 'npx',
  timeout: 1,
);

void main() {
  group('StdioMcpConnector', () {
    test('只接 stdio，且启用即连接', () {
      const connector = StdioMcpConnector(launchers: []);

      expect(connector.supports(_stdio), isTrue);
      expect(
        connector.supports(_stdio.copyWith(type: McpServerType.sse)),
        isFalse,
      );
      expect(connector.connectsEagerly, isTrue);
    });

    test('缺少启动命令时报错，不去拉进程', () async {
      final launcher = _FakeLauncher(accepts: true);
      final connector = StdioMcpConnector(launchers: [launcher]);

      await expectLater(
        connector.connect(_stdio.copyWith(command: '  '), onLog: (_) {}),
        throwsA(
          isA<McpTransportException>().having(
            (e) => e.message,
            'message',
            contains('缺少启动命令'),
          ),
        ),
      );
      expect(launcher.launched, isEmpty);
    });

    test('没有 launcher 能拉起时提示未选择运行环境', () async {
      final connector = StdioMcpConnector(
        launchers: [_FakeLauncher(accepts: false)],
      );

      await expectLater(
        connector.connect(_stdio, onLog: (_) {}),
        throwsA(
          isA<McpTransportException>().having(
            (e) => e.message,
            'message',
            contains('未选择运行环境'),
          ),
        ),
      );
    });

    test('按顺序选第一个能拉起的 launcher，stderr 进日志', () async {
      final skipped = _FakeLauncher(accepts: false);
      final first = _FakeLauncher(accepts: true);
      final second = _FakeLauncher(accepts: true);
      final connector = StdioMcpConnector(launchers: [skipped, first, second]);
      final logs = <String>[];

      final client = await connector.connect(_stdio, onLog: logs.add);
      first.process.err.add(utf8.encode('listening\n'));
      await pumpEventQueue();

      expect(first.launched, [_stdio]);
      expect(skipped.launched, isEmpty);
      expect(second.launched, isEmpty);
      expect(logs, ['listening']);
      await client.close();
      expect(first.process.isClosed, isTrue);
    });

    test('握手失败时结束已拉起的进程', () async {
      final launcher = _FakeLauncher(
        accepts: true,
        process: _FakeProcess(isMute: true),
      );
      final connector = StdioMcpConnector(launchers: [launcher]);

      await expectLater(
        connector.connect(_stdio, onLog: (_) {}),
        throwsA(isA<McpRpcException>()),
      );
      expect(launcher.process.isClosed, isTrue);
    });
  });

  group('HttpMcpConnector', () {
    final connector = HttpMcpConnector(dio: Dio.new);
    const http = McpServer(id: 'h', name: 'remote', type: McpServerType.sse);

    test('接三种 HTTP 类型，按需连接', () {
      expect(connector.supports(http), isTrue);
      expect(
        connector.supports(http.copyWith(type: McpServerType.streamableHttp)),
        isTrue,
      );
      expect(
        connector.supports(http.copyWith(type: McpServerType.httpStream)),
        isTrue,
      );
      expect(connector.supports(_stdio), isFalse);
      expect(connector.connectsEagerly, isFalse);
    });

    test('缺少 URL 时报错', () {
      expect(
        () => connector.connect(http, onLog: (_) {}),
        throwsA(
          isA<McpTransportException>().having(
            (e) => e.message,
            'message',
            contains('缺少 URL'),
          ),
        ),
      );
    });
  });
}