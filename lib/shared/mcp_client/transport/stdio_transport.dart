import 'dart:async';
import 'dart:convert';

import 'package:aetherlink_flutter/shared/mcp_client/mcp_exceptions.dart';
import 'package:aetherlink_flutter/shared/mcp_client/process/mcp_process.dart';
import 'package:aetherlink_flutter/shared/mcp_client/transport/mcp_transport.dart';

/// [McpTransport] over a child process's stdio. MCP stdio 框架为
/// newline-delimited JSON-RPC（每条消息一行）：stdout 按行解帧、stdin 按行
/// 写入；stderr 是 server 的启动/运行日志，经 [onLog] 交给上层。
class StdioMcpTransport implements McpTransport {
  StdioMcpTransport(this._process, {void Function(String line)? onLog})
    : _onLog = onLog;

  final McpProcess _process;
  final void Function(String line)? _onLog;

  final _controller = StreamController<Map<String, Object?>>.broadcast();
  StreamSubscription<String>? _outSub;
  StreamSubscription<String>? _errSub;
  bool _closed = false;

  @override
  Stream<Map<String, Object?>> get messages => _controller.stream;

  @override
  void setProtocolVersion(String version) {
    // stdio 无 header，协商版本只在 initialize 报文里体现，这里无事可做。
  }

  @override
  Future<void> start() async {
    // 后端实现给的实际是 Stream<Uint8List>，先 cast 回 List<int> 再解码，
    // 否则 transform 在运行时报 Utf8Decoder 不是 StreamTransformer<Uint8List, String>。
    _outSub = _process.stdout
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_onLine, onError: (_) {});
    _errSub = _process.stderr
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) => _onLog?.call(line), onError: (_) {});
    unawaited(
      _process.done.whenComplete(() {
        if (_closed) return;
        _closed = true;
        final code = _process.exitCode;
        final reason = '进程退出${code != null ? '，退出码 $code' : ''}';
        _onLog?.call('[$reason]');
        if (!_controller.isClosed) {
          // 先报错再关流：在途请求立即带着退出原因失败，而不是干等到超时。
          _controller.addError(McpTransportException('stdio MCP $reason'));
          _controller.close();
        }
      }),
    );
  }

  void _onLine(String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) return;
    // npx 安装进度等非 JSON 行可能混进 stdout，按日志处理而不是断流。
    final Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } catch (_) {
      _onLog?.call(trimmed);
      return;
    }
    if (decoded is Map<String, dynamic> && !_controller.isClosed) {
      _controller.add(decoded.cast<String, Object?>());
    }
  }

  @override
  Future<void> send(Map<String, Object?> message) async {
    if (_closed) {
      throw const McpTransportException('stdio MCP 进程已退出');
    }
    _process.write(utf8.encode('${jsonEncode(message)}\n'));
  }

  @override
  Future<void> close() async {
    final wasClosed = _closed;
    _closed = true;
    await _outSub?.cancel();
    await _errSub?.cancel();
    if (!wasClosed) await _process.close();
    if (!_controller.isClosed) await _controller.close();
  }
}
