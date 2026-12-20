import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/app/di/mcp_connection_access.dart';
import 'package:aetherlink_flutter/features/chat/application/tools/tool_executor.dart';
import 'package:aetherlink_flutter/features/chat/application/tools/tool_routes.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';
import 'package:aetherlink_flutter/shared/mcp_client/connection/mcp_connection_manager.dart';
import 'package:aetherlink_flutter/shared/mcp_client/connection/mcp_connector.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_client.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_server_kind.dart';
import 'package:aetherlink_flutter/shared/mcp_client/transport/mcp_transport.dart';

/// Answers the handshake; a `tools/call` is answered only when [answersCalls].
class _Transport implements McpTransport {
  _Transport({required this.answersCalls});

  final bool answersCalls;
  final _controller = StreamController<Map<String, Object?>>.broadcast();
  final sent = <Map<String, Object?>>[];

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
    final isCall = message['method'] == 'tools/call';
    if (isCall && !answersCalls) return;
    _controller.add({
      'jsonrpc': '2.0',
      'id': id,
      'result': {
        if (isCall)
          'content': [
            {'type': 'text', 'text': 'done'},
          ],
      },
    });
  }

  @override
  Future<void> close() async {
    if (!_controller.isClosed) await _controller.close();
  }
}

class _Connector implements McpConnector {
  _Connector(this.transport);

  final _Transport transport;

  @override
  bool get connectsEagerly => false;

  @override
  bool supports(McpServer server) => server.isExternal;

  @override
  Future<McpClient> connect(
    McpServer server, {
    required void Function(String line) onLog,
  }) => connectOrClose(McpClient(transport: transport));
}

final _refProvider = Provider<Ref>((ref) => ref);

const _server = McpServer(
  id: 's',
  name: 'remote',
  type: McpServerType.streamableHttp,
  isActive: true,
);

void main() {
  ({ChatToolExecutor executor, _Transport transport}) setUpExecutor({
    required bool answersCalls,
  }) {
    final transport = _Transport(answersCalls: answersCalls);
    final manager = McpConnectionManager(connectors: [_Connector(transport)]);
    final container = ProviderContainer(
      overrides: [mcpConnectionManagerProvider.overrideWithValue(manager)],
    );
    addTearDown(() async {
      await manager.dispose();
      container.dispose();
    });
    final executor = ChatToolExecutor(
      () => container.read(_refProvider),
      assistantId: () => 'assistant',
    );
    return (executor: executor, transport: transport);
  }

  test('外部工具正常返回结果', () async {
    final (:executor, transport: _) = setUpExecutor(answersCalls: true);

    final result = await executor.runTool(
      const RemoteToolRoute(_server, 'tool'),
      'remote-tool',
      const {},
    );

    expect(result.isError, isFalse);
    expect(result.text, 'done');
  });

  test('取消信号让在途的外部工具调用立即以「已取消」结束，并通知服务端', () async {
    final (:executor, :transport) = setUpExecutor(answersCalls: false);
    final cancel = Completer<void>();

    final pending = executor.runTool(
      const StdioToolRoute(_server, 'tool'),
      'remote-tool',
      const {},
      cancelSignal: cancel.future,
    );
    await pumpEventQueue();
    cancel.complete();
    final result = await pending.timeout(const Duration(seconds: 2));

    expect(result.isError, isTrue);
    expect(result.text, '工具 remote-tool 调用已取消');
    expect(transport.sent.last['method'], 'notifications/cancelled');
  });
}