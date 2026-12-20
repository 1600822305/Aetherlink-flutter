import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_tool.dart';
import 'package:aetherlink_flutter/shared/mcp_client/connection/mcp_connector.dart';
import 'package:aetherlink_flutter/shared/mcp_client/connection/mcp_server_runtime.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_client.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_discovered_tool.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_exceptions.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_server_kind.dart';

/// The single entry point to external MCP servers: caches one live
/// [McpClient] per configured server, whatever its transport. Callers hand it
/// a [McpServer] and never branch on the server type.
///
/// It owns the connection lifecycle:
///   * lazy connect, with concurrent callers sharing one in-flight attempt;
///   * reconnect when the server's connection config changed since the cached
///     connection was opened;
///   * eviction when the connection drops, so the next call reconnects;
///   * following the configured server list ([reconcile]), so code that edits
///     the list never starts or stops connections itself;
///   * observable per-server status + log tail for the settings UI.
class McpConnectionManager {
  McpConnectionManager({required List<McpConnector> connectors})
    : _connectors = connectors;

  final List<McpConnector> _connectors;
  final _live = <String, _LiveConnection>{};
  final _pending = <String, _PendingConnection>{};
  // 每次停止/换配置递增：让仍在途的旧建连完成后自行关闭，不进缓存。
  final _generations = <String, int>{};
  final _status = <String, McpServerStatus>{};
  final _errors = <String, String>{};
  final _logs = <String, Queue<String>>{};
  final _changes = StreamController<String>.broadcast();
  Map<String, McpServer>? _configured;
  bool _isDisposed = false;

  /// Whether some connector can reach [server] (i.e. it is an external server
  /// of a supported transport).
  bool supports(McpServer server) => _connectorFor(server) != null;

  McpConnector? _connectorFor(McpServer server) =>
      _connectors.where((c) => c.supports(server)).firstOrNull;

  /// Brings the live connections in line with the configured [servers] — the
  /// one place a configuration change turns into a connection change:
  ///   * a removed server, or an enabled one that was disabled or had its
  ///     connection config changed, is closed;
  ///   * a server whose connector [McpConnector.connectsEagerly] is started
  ///     when the user switches it from disabled to enabled.
  /// Everything else stays lazy: a server added already enabled, one whose
  /// config changed, and (the first call only records the baseline) servers
  /// left enabled by an earlier session all connect on first use. Start
  /// failures are not thrown; they show up in [stateOf].
  Future<void> reconcile(List<McpServer> servers) async {
    final previous = _configured;
    final next = {
      for (final server in servers)
        if (supports(server)) server.id: server,
    };
    _configured = next;
    if (previous == null) return;

    bool isUnchanged(McpServer old, McpServer current) =>
        _fingerprint(old) == _fingerprint(current);

    for (final old in previous.values) {
      final current = next[old.id];
      final isGone = current == null;
      final isStale =
          current != null &&
          old.isActive &&
          (!current.isActive || !isUnchanged(old, current));
      if (isGone || isStale) await closeServer(old);
    }

    final starts = <Future<void>>[];
    for (final server in next.values) {
      if (!server.isActive || !_connectorFor(server)!.connectsEagerly) continue;
      final old = previous[server.id];
      if (old == null || old.isActive) continue;
      starts.add(restartServer(server).then((_) {}, onError: (Object _) {}));
    }
    await Future.wait(starts);
  }

  /// 状态变化通知（值为 server id），订阅后拉取 [stateOf]。
  Stream<String> get changes => _changes.stream;

  /// [serverId] 的当前运行状态 + 日志尾部快照。
  McpServerRuntimeState stateOf(String serverId) => McpServerRuntimeState(
    status: _status[serverId] ?? McpServerStatus.stopped,
    error: _errors[serverId],
    logs: List.unmodifiable(_logs[serverId] ?? const <String>[]),
  );

  /// Discovers [server]'s tools over a live connection, filtering out any in
  /// `disabledTools`.
  Future<List<McpDiscoveredTool>> listTools(McpServer server) async {
    final tools = await _run(
      server,
      (client) => client.listTools(server.name),
      isIdempotent: true,
    );
    final disabled = server.disabledTools?.toSet() ?? const <String>{};
    if (disabled.isEmpty) return tools;
    return tools.where((t) => !disabled.contains(t.toolName)).toList();
  }

  /// Calls [toolName] on [server], honouring the configured timeout.
  Future<McpToolResult> callTool(
    McpServer server,
    String toolName,
    Map<String, Object?> arguments,
  ) => _run(
    server,
    (client) => client.callTool(
      toolName,
      arguments,
      timeout: server.requestTimeout,
    ),
    isIdempotent: false,
  );

  /// Closes [server]'s connection (stopping its process, for stdio) and drops
  /// it from the cache. The next call reconnects.
  Future<void> closeServer(McpServer server) async {
    await _drop(server.id);
    _setStatus(server.id, McpServerStatus.stopped);
  }

  /// 停掉再重新拉起（设置页「重启」按钮 / stdio 启用开关）。
  Future<void> restartServer(McpServer server) async {
    await closeServer(server);
    _logs.remove(server.id);
    await _clientFor(server);
  }

  /// Closes every cached connection (owning provider disposes).
  Future<void> dispose() async {
    _isDisposed = true;
    final live = _live.values.toList();
    _live.clear();
    _pending.clear();
    for (final connection in live) {
      await connection.client.close();
    }
    await _changes.close();
  }

  /// Runs [action] on [server]'s connection. A transport failure means the
  /// connection is dead: it is evicted, and the action is retried once on a
  /// fresh connection when that is safe — always for an [isIdempotent]
  /// action, and for any action when the server rejected it up front because
  /// the session expired. A tool call that may already have run is not
  /// repeated.
  Future<T> _run<T>(
    McpServer server,
    Future<T> Function(McpClient client) action, {
    required bool isIdempotent,
  }) async {
    var hasRetried = false;
    while (true) {
      final client = await _clientFor(server);
      try {
        return await action(client);
      } on McpTransportException catch (error) {
        await _evict(server.id, client, error);
        final canRetry =
            !hasRetried && (isIdempotent || error is McpSessionExpiredException);
        if (!canRetry) rethrow;
        hasRetried = true;
      }
    }
  }

  Future<McpClient> _clientFor(McpServer server) async {
    final id = server.id;
    final fingerprint = _fingerprint(server);
    final live = _live[id];
    if (live != null) {
      if (live.fingerprint == fingerprint) return live.client;
      await _drop(id);
    }
    final pending = _pending[id];
    if (pending != null) {
      if (pending.fingerprint == fingerprint) return pending.future;
      await _drop(id);
    }
    final future = _connect(server, fingerprint);
    final entry = _PendingConnection(future, fingerprint);
    _pending[id] = entry;
    try {
      return await future;
    } finally {
      if (identical(_pending[id], entry)) _pending.remove(id);
    }
  }

  Future<McpClient> _connect(McpServer server, String fingerprint) async {
    final id = server.id;
    final generation = _generations[id] ?? 0;
    _setStatus(id, McpServerStatus.starting);
    try {
      final connector = _connectorFor(server);
      if (connector == null) {
        throw McpTransportException('不支持的 MCP 服务器类型: ${server.type.name}');
      }
      final client = await connector.connect(
        server,
        onLog: (line) => _appendLog(id, line),
      );
      if (_isDisposed || (_generations[id] ?? 0) != generation) {
        await client.close();
        throw const McpTransportException('MCP 服务器已停止');
      }
      _live[id] = _LiveConnection(client, fingerprint);
      _setStatus(id, McpServerStatus.running);
      // 连接意外断开（进程被杀、SSE 长连接中断）→ 剔除并标错误，下次调用重连。
      unawaited(
        client.closed.then((_) {
          if (!identical(_live[id]?.client, client)) return;
          _live.remove(id);
          _setError(id, client.closeError ?? '连接已断开');
          unawaited(client.close());
        }),
      );
      return client;
    } on Object catch (error) {
      if (!_isDisposed && (_generations[id] ?? 0) == generation) {
        _setError(id, error);
      }
      rethrow;
    }
  }

  /// Closes [client] after it failed with [error]; the server is marked as
  /// errored unless a newer connection already replaced this one.
  Future<void> _evict(String id, McpClient client, Object error) async {
    if (identical(_live[id]?.client, client)) {
      _live.remove(id);
      _setError(id, error);
    }
    await client.close();
  }

  /// Closes whatever is live or in flight for [id] without touching status.
  Future<void> _drop(String id) async {
    _generations[id] = (_generations[id] ?? 0) + 1;
    _pending.remove(id);
    await _live.remove(id)?.client.close();
  }

  void _appendLog(String id, String line) {
    final queue = _logs.putIfAbsent(id, Queue.new);
    queue.addLast(line);
    while (queue.length > kMcpLogMaxLines) {
      queue.removeFirst();
    }
    _notify(id);
  }

  void _setStatus(String id, McpServerStatus status) {
    _status[id] = status;
    _errors.remove(id);
    _notify(id);
  }

  void _setError(String id, Object error) {
    _status[id] = McpServerStatus.error;
    _errors[id] = switch (error) {
      McpTransportException(:final message) => message,
      McpRpcException(:final message) => message,
      _ => '$error',
    };
    _notify(id);
  }

  void _notify(String id) {
    if (!_changes.isClosed) _changes.add(id);
  }

  /// 决定「同一条连接是否还能复用」的配置指纹：连接参数任何一项变了都要
  /// 重连。名称、描述、禁用工具等不影响连接，不计入。
  static String _fingerprint(McpServer server) => jsonEncode([
    server.type.name,
    server.baseUrl,
    _sorted(server.headers),
    server.command,
    server.args,
    _sorted(server.env),
    server.cwd,
    server.workspaceId,
    server.timeout,
  ]);

  static List<List<String>>? _sorted(Map<String, String>? map) {
    if (map == null) return null;
    final keys = map.keys.toList()..sort();
    return [
      for (final key in keys) [key, map[key]!],
    ];
  }
}

class _LiveConnection {
  const _LiveConnection(this.client, this.fingerprint);

  final McpClient client;
  final String fingerprint;
}

class _PendingConnection {
  const _PendingConnection(this.future, this.fingerprint);

  final Future<McpClient> future;
  final String fingerprint;
}
