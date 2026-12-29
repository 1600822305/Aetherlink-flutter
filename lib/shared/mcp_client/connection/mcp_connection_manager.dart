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
import 'package:aetherlink_flutter/shared/mcp_client/mcp_redaction.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_server_kind.dart';

class McpProbeFailure implements Exception {
  const McpProbeFailure(this.stage, this.cause);
  final String stage;
  final Object cause;
  @override
  String toString() => '$stage: $cause';
}

typedef McpProbeResult = ({
  List<McpDiscoveredTool> tools,
  bool reused,
  bool isolated,
  int elapsedMs,
});

typedef _Diagnostic = ({String original, String redacted});

_Diagnostic _diagnostic(String text, McpServer? server) => (
  original: text,
  redacted: server == null
      ? redactMcpText(text)
      : redactMcpDiagnostic(server, text),
);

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
///
/// And it keeps tool discovery cheap, since that runs on every chat turn: the
/// tool list is cached per connection, several servers are discovered in
/// parallel ([discoverTools]), and a server that failed to connect is not
/// retried until a cooldown passes.
class McpConnectionManager {
  McpConnectionManager({
    required List<McpConnector> connectors,
    Duration reconnectCooldown = kMcpReconnectCooldown,
    DateTime Function() now = DateTime.now,
    Set<String> reservedToolNames = const {},
    Future<Set<String>> Function()? readConflicts,
    Future<void> Function(Set<String>)? saveConflicts,
  }) : _connectors = connectors,
       _reconnectCooldown = reconnectCooldown,
       _now = now,
       _reserved = reservedToolNames,
       _readConflicts = readConflicts,
       _saveConflicts = saveConflicts;

  final Set<String> _reserved;
  final Future<Set<String>> Function()? _readConflicts;
  final Future<void> Function(Set<String>)? _saveConflicts;
  final _conflicts = <String>{};
  Future<void>? _loadingNames;
  Future<void>? _savingNames;
  int _savedConflictCount = 0;
  final _discoveries =
      <String, ({McpServer server, Future<void> done, Future<void> ready})>{};
  final _discoveryRetryAt = <String, DateTime>{};

  Future<void> _restoreNames() async {
    final read = _readConflicts;
    if (read == null) return;
    try {
      _conflicts.addAll(await read());
      _savedConflictCount = _conflicts.length;
    } on Object {
      // 设置存储恢复后允许重新读取，不能把一次失败永久缓存为失败的 Future。
      _loadingNames = null;
      throw const McpRpcException('无法读取工具名称映射，请检查存储');
    }
  }

  // 冲突只增不减。合并同批写入，存储暂不可用时在下次发现后补写。
  Future<void> _persistNames(String id) async {
    final save = _saveConflicts;
    if (save == null) return;
    try {
      while (_savedConflictCount < _conflicts.length) {
        final snapshot = Set<String>.unmodifiable(_conflicts);
        await save(snapshot);
        _savedConflictCount = snapshot.length;
      }
    } on Object {
      if (!_isDisposed) _appendLog(id, '工具名称映射保存失败，刷新工具清单时会重试。');
    }
  }

  // 仅持久化发生过冲突的旧名称。慢服务器重连前也不能把有歧义的旧名重新分配出去。
  void _publishTools(
    McpServer server,
    _LiveConnection live,
    List<McpDiscoveredTool> tools,
  ) {
    final id = server.id;
    final previous = live.rawTools;
    if (previous != null &&
        live.toolsServerName == server.name &&
        previous.length == tools.length &&
        tools.indexed.every((entry) {
          final before = previous[entry.$1];
          final after = entry.$2;
          return before.toolName == after.toolName &&
              before.definition.description == after.definition.description &&
              jsonEncode(before.definition.inputSchema) ==
                  jsonEncode(after.definition.inputSchema);
        })) {
      return;
    }
    live.rawTools = tools;
    live.toolsServerName = server.name;
    final seen = <String>{};
    final newConflicts = <String>{};
    for (final connection in _live.values) {
      for (final tool in connection.rawTools ?? const <McpDiscoveredTool>[]) {
        final base = tool.definition.name;
        if (!seen.add(base) && _conflicts.add(base)) newConflicts.add(base);
      }
    }
    final affected = {
      id,
      if (newConflicts.isNotEmpty)
        for (final entry in _live.entries)
          if (entry.value.rawTools?.any(
                (t) => newConflicts.contains(t.definition.name),
              ) ??
              false)
            entry.key,
    };
    final used = {
      ..._reserved,
      ...seen,
      for (final entry in _live.entries)
        if (!affected.contains(entry.key))
          for (final t in entry.value.tools ?? const <McpDiscoveredTool>[])
            t.definition.name,
    };
    for (final serverId in affected.toList()..sort()) {
      final connection = _live[serverId]!;
      final raw = connection.rawTools!;
      final mapped = <McpDiscoveredTool>[];
      for (final tool in raw) {
        final base = tool.definition.name;
        var name = base;
        if (_reserved.contains(base) || _conflicts.contains(base)) {
          var attempt = 0;
          do {
            name = disambiguateMcpToolName(
              base,
              serverId,
              tool.toolName,
              attempt: attempt++,
            );
          } while (!used.add(name));
        }
        mapped.add(tool.withName(name));
      }
      connection.tools = List.unmodifiable(mapped);
      _changed(serverId);
    }
  }

  final List<McpConnector> _connectors;
  final Duration _reconnectCooldown;
  final DateTime Function() _now;
  final _failures = <String, _ConnectFailure>{};
  final _dirtyLogs = <String>{};
  Timer? _logNotifyTimer;
  final _live = <String, _LiveConnection>{};
  final _pending = <String, _PendingConnection>{};
  // 丢弃旧连接在退出过程中迟到的日志。
  final _generations = <String, int>{};
  final _status = <String, McpServerStatus>{};
  final _errors = <String, _Diagnostic>{};
  final _logs = <String, Queue<_Diagnostic>>{};
  final _changes = StreamController<String>.broadcast();
  Map<String, McpServer>? _configured;
  bool _isDisposed = false;
  Map<String, McpServer>? _desired;
  final _discoveryErrors = <String, _Diagnostic>{};
  final _catalogChanges = StreamController<String>.broadcast();
  final _catalogVersions = <String, int>{};
  int catalogVersion(String id) => _catalogVersions[id] ?? 0;
  Stream<String> get catalogChanges => _catalogChanges.stream;

  // 配置提交后立即撤销旧路由，不等慢速进程退出或对账队列排空。
  void setDesiredServers(List<McpServer> servers) {
    final previous = _desired;
    _desired = {for (final s in servers) s.id: s};
    if (previous == null) return;
    for (final old in previous.values) {
      final next = _desired![old.id];
      if (old == next) continue;
      _discoveryRetryAt.remove(old.id);
      _discoveryErrors.remove(old.id);
      _discoveries.remove(old.id);
      final replace =
          next == null ||
          !next.isActive ||
          _fingerprint(old) != _fingerprint(next);
      if (replace) {
        _logs.remove(old.id);
        _pending.remove(old.id)?.cancel();
      }
      final live = _live[old.id];
      if (live == null) continue;
      if (replace || next.name != old.name) {
        // 两轮之间改名又改回时，配置值相同，目录仍须知道原清单已失效。
        final hadTools = live.tools != null;
        live.invalidateTools();
        if (hadTools) _changed(old.id);
      } else if (live.pendingTools != null) {
        live.pendingTools = null;
        live.toolsVersion++;
      }
    }
  }

  bool _isCurrent(McpServer server) {
    final current = _desired ?? _configured;
    return !_isDisposed &&
        (current == null || (server.isActive && current[server.id] == server));
  }

  void _checkCurrent(McpServer server) {
    if (!_isCurrent(server)) {
      throw const McpTransportException('服务器已停用、删除或配置已变更');
    }
  }

  void _changed(String id) {
    _catalogVersions[id] = catalogVersion(id) + 1;
    if (!_catalogChanges.isClosed) _catalogChanges.add(id);
    _notify(id);
  }

  String? discoveryError(String id) => _discoveryErrors[id]?.redacted;

  List<McpDiscoveredTool>? cachedTools(
    McpServer server, {
    bool includeDisabled = false,
  }) {
    final live = _live[server.id];
    if (!_isCurrent(server) ||
        live == null ||
        (!identical(server, live.server) &&
            live.fingerprint != _fingerprint(server)) ||
        live.toolsServerName != server.name ||
        live.tools == null) {
      return null;
    }
    if (includeDisabled || (server.disabledTools?.isEmpty ?? true)) {
      return live.tools;
    }
    return List.unmodifiable(
      live.tools!.where((t) => !server.disabledTools!.contains(t.toolName)),
    );
  }

  Future<McpProbeResult> probe(
    McpServer server, {
    required bool isolated,
    bool restart = false,
    Future<void>? cancelSignal,
  }) async {
    final pool = isolated
        ? McpConnectionManager(
            connectors: _connectors,
            reservedToolNames: _reserved,
          )
        : this;
    final watch = Stopwatch()..start();
    final reused =
        !isolated &&
        !restart &&
        _live[server.id]?.fingerprint == _fingerprint(server);
    var stage = 'connect';
    var cancelled = false;
    Future<List<McpDiscoveredTool>> run() async {
      if (!isolated && !server.isActive) {
        throw const McpTransportException('服务器已停用');
      }
      if (restart) {
        pool._checkCurrent(server);
        await pool.closeServer(server);
        pool._logs.remove(server.id);
      }
      if (cancelled) throw const McpCancelledException();
      pool._failures.remove(server.id);
      final client = await pool._clientFor(server);
      if (cancelled) throw const McpCancelledException();
      pool._checkCurrent(server);
      stage = 'discovery';
      try {
        await pool._toolsOf(server, client, refresh: true);
      } on McpTransportException catch (error) {
        await pool._evict(server.id, client, error);
        rethrow;
      }
      pool._checkCurrent(server);
      return pool.cachedTools(server) ??
          (throw const McpRpcException('工具清单已失效，请重新获取'));
    }

    try {
      final tools = await Future.any([
        run(),
        if (cancelSignal != null)
          cancelSignal.then<List<McpDiscoveredTool>>((_) {
            cancelled = true;
            throw const McpCancelledException();
          }),
      ]);
      return (
        tools: tools,
        reused: reused,
        isolated: isolated,
        elapsedMs: watch.elapsedMilliseconds,
      );
    } on McpCancelledException {
      rethrow;
    } on Object catch (error) {
      throw McpProbeFailure(
        stage == 'connect' && error is McpRpcException ? 'handshake' : stage,
        error,
      );
    } finally {
      if (isolated) await pool.dispose();
    }
  }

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

    final stops = <Future<void>>[];
    for (final old in previous.values) {
      final current = next[old.id];
      final isGone = current == null;
      final isStale =
          current != null &&
          old.isActive &&
          (!current.isActive || !isUnchanged(old, current));
      if (isGone || isStale) {
        // 对账排队期间，新请求可能已经建立了最新配置的连接。
        final desired = _desired?[old.id];
        if (desired != null && desired.isActive) {
          final active =
              _live[old.id]?.fingerprint ?? _pending[old.id]?.fingerprint;
          if (active != null &&
              active != _fingerprint(old) &&
              active == _fingerprint(desired)) {
            continue;
          }
        }
        _logs.remove(old.id);
        stops.add(closeServer(old));
      }
    }
    if (stops.isNotEmpty) await Future.wait(stops);

    final starts = <Future<void>>[];
    for (final server in next.values) {
      if (!server.isActive) continue;
      final old = previous[server.id];
      if (old == null || old.isActive) continue;
      starts.add(ensureStarted(server.id));
    }
    await Future.wait(starts);
  }

  /// 接入档案不一定改变全局开关。显式启用时按最新配置补启动，
  /// 复用正在启动或运行的进程，不影响其他档案，远程连接仍按需建立。
  Future<void> ensureStarted(String id) async {
    final server = _configured?[id];
    if (_isDisposed ||
        server == null ||
        !_isCurrent(server) ||
        _connectorFor(server)?.connectsEagerly != true) {
      return;
    }
    if (!_live.containsKey(id) && !_pending.containsKey(id)) {
      _failures.remove(id);
      _logs.remove(id);
    }
    try {
      await _clientFor(server);
    } on Object {
      // 连接失败由 _connect 写入状态，用户可查看日志或主动重试。
    }
  }

  /// 状态变化通知（值为 server id），订阅后拉取 [stateOf]。
  Stream<String> get changes => _changes.stream;

  /// [serverId] 的当前运行状态 + 日志尾部快照。
  McpServerRuntimeState stateOf(String serverId, {bool includeLogs = true}) =>
      McpServerRuntimeState(
        status: _status[serverId] ?? McpServerStatus.stopped,
        error: _errors[serverId]?.redacted,
        logs: includeLogs
            ? List.unmodifiable(
                _logs[serverId]?.map((line) => line.redacted) ??
                    const <String>[],
              )
            : const [],
      );

  /// 仅供本机「查看日志」。模型和工具结果继续使用 [stateOf]。
  McpServerRuntimeState localLogOf(String serverId) => McpServerRuntimeState(
    status: _status[serverId] ?? McpServerStatus.stopped,
    error: (_errors[serverId] ?? _discoveryErrors[serverId])?.original,
    logs: List.unmodifiable(
      _logs[serverId]?.map((line) => line.original) ?? const <String>[],
    ),
  );

  /// Discovers [server]'s tools over a live connection, filtering out any in
  /// `disabledTools`. The list is fetched once per connection and reused until
  /// the connection is replaced or the server announces a change; [refresh]
  /// forces a fetch.
  Future<List<McpDiscoveredTool>> listTools(
    McpServer server, {
    bool refresh = false,
  }) async {
    if (!refresh) {
      final cached = cachedTools(server);
      if (cached != null) return cached;
    }
    await _run(
      server,
      (client) => _toolsOf(server, client, refresh: refresh),
      isIdempotent: true,
    );
    _checkCurrent(server);
    return cachedTools(server) ??
        (throw const McpRpcException('工具清单已失效，请重新获取'));
  }

  Future<void> _discover(McpServer server) async {
    try {
      await listTools(server);
    } on Object {
      // 单台失败不影响其他服务器，具体原因由连接状态与发现快照提供。
    }
  }

  /// Discovers the tools of several [servers] at once, keyed by server id.
  /// A server that cannot be reached — or has not answered within [deadline]
  /// — is simply absent, so one slow or broken server never holds up the
  /// others; its connection attempt carries on in the background and the
  /// reason shows in [stateOf].
  Future<Map<String, List<McpDiscoveredTool>>> discoverTools(
    Iterable<McpServer> servers, {
    Duration? deadline,
  }) async {
    final targets = {for (final s in servers) s.id: s};
    final waiting = <Future<void>>[];
    for (final server in targets.values) {
      if (cachedTools(server) != null || !_isCurrent(server)) continue;
      final id = server.id;
      final retryAt = _discoveryRetryAt[id];
      if (retryAt != null && _now().isBefore(retryAt)) continue;
      final active = _discoveries[id];
      if (active != null && active.server == server) {
        waiting.add(deadline == null ? active.done : active.ready);
        continue;
      }
      final done = _discover(server);
      final ready = deadline == null
          ? done
          : deadline == Duration.zero
          ? Future<void>.value()
          : done.timeout(deadline, onTimeout: () {});
      _discoveries[id] = (server: server, done: done, ready: ready);
      unawaited(
        done.whenComplete(() {
          if (identical(_discoveries[id]?.done, done)) _discoveries.remove(id);
        }),
      );
      waiting.add(ready);
    }
    if (waiting.isNotEmpty && deadline != Duration.zero) {
      final all = Future.wait(waiting).then<void>((_) {});
      await (deadline == null ? all : all.timeout(deadline, onTimeout: () {}));
    }
    // 同批后到的清单可能导致先到的工具改名，必须在同一个同步快照内取结果。
    return {
      for (final server in targets.values)
        if (cachedTools(server) case final tools?) server.id: tools,
    };
  }

  /// Calls [toolName] on [server], honouring the configured timeout.
  /// [cancelSignal] aborts the call (see [McpClient.callTool]).
  Future<McpToolResult> callTool(
    McpServer server,
    String toolName,
    Map<String, Object?> arguments, {
    Future<void>? cancelSignal,
    bool Function()? canCall,
  }) async {
    _checkCurrent(server);
    if (server.disabledTools?.contains(toolName) ?? false) {
      throw const McpTransportException('工具已禁用');
    }
    var isRetry = false;
    return _run(server, (client) async {
      if (isRetry && canCall != null) {
        // 会话过期后新连接没有清单。必须重新发现并复核原路由才能重发。
        await _toolsOf(server, client, refresh: false);
      }
      isRetry = true;
      _checkCurrent(server);
      if (canCall != null && !canCall()) {
        throw const McpRpcException('MCP 授权或清单已变更，请重新装载');
      }
      return client.callTool(
        toolName,
        arguments,
        timeout: server.requestTimeout,
        cancelSignal: cancelSignal,
      );
    }, isIdempotent: false);
  }

  Future<List<McpDiscoveredTool>> _toolsOf(
    McpServer server,
    McpClient client, {
    required bool refresh,
  }) async {
    _LiveConnection? current() {
      final live = _live[server.id];
      return live != null && identical(live.client, client) ? live : null;
    }

    final cached = current();
    // 暴露给模型的工具名里织入了服务器名，改名后缓存的名字就不对了。
    if (!refresh &&
        cached?.tools != null &&
        cached!.toolsServerName == server.name) {
      return cached.tools!;
    }
    if (cached == null) throw const McpTransportException('连接已替换');
    if (cached.pendingTools != null && cached.pendingServer == server) {
      return cached.pendingTools!;
    }
    final version = ++cached.toolsVersion;
    Future<List<McpDiscoveredTool>> fetch() async {
      try {
        final tools = await client.listTools(server.name);
        await (_loadingNames ??= _restoreNames());
        if (!_isCurrent(server) ||
            current() == null ||
            cached.toolsVersion != version) {
          throw const McpRpcException('工具清单已失效，请重新获取');
        }
        _discoveryRetryAt.remove(server.id);
        _discoveryErrors.remove(server.id);
        _publishTools(server, cached, tools);
        if (_saveConflicts != null && _savedConflictCount < _conflicts.length) {
          await (_savingNames ??= _persistNames(server.id).whenComplete(() {
            _savingNames = null;
          }));
          if (!_isCurrent(server) ||
              current() == null ||
              cached.toolsVersion != version) {
            throw const McpRpcException('工具清单已失效，请重新获取');
          }
        }
        return cached.tools!;
      } on Object catch (error) {
        if (current() != null &&
            cached.toolsVersion == version &&
            _isCurrent(server)) {
          final hadTools = cached.tools != null;
          cached.rawTools = null;
          cached.tools = null;
          _discoveryRetryAt[server.id] = _now().add(_reconnectCooldown);
          _discoveryErrors[server.id] = _diagnostic(_describe(error), server);
          if (hadTools) _changed(server.id);
          _notify(server.id);
        }
        rethrow;
      } finally {
        if (cached.toolsVersion == version) cached.pendingTools = null;
      }
    }

    cached.pendingServer = server;
    final pending = fetch();
    cached.pendingTools = pending;
    return pending;
  }

  /// Closes [server]'s connection (stopping its process, for stdio) and drops
  /// it from the cache. The next call reconnects.
  Future<void> closeServer(McpServer server) async {
    // 旧进程退出可能慢于下一次启动，不能在等待结束后覆盖新连接的状态。
    _setStatus(server.id, McpServerStatus.stopped);
    await _drop(server.id);
  }

  /// 停掉再重新拉起（设置页「重启」按钮 / stdio 启用开关）。
  Future<void> restartServer(McpServer server) async {
    _checkCurrent(server);
    if (!server.isActive) throw const McpTransportException('服务器已停用');
    await closeServer(server);
    _logs.remove(server.id);
    await _clientFor(server);
  }

  /// Closes every cached connection (owning provider disposes).
  Future<void> dispose() async {
    _isDisposed = true;
    _logNotifyTimer?.cancel();
    _logs.clear();
    _errors.clear();
    _discoveryErrors.clear();
    final live = _live.values.toList();
    _live.clear();
    for (final entry in _pending.values) {
      entry.cancel();
    }
    _pending.clear();
    for (final connection in live) {
      await connection.client.close();
    }
    await _savingNames;
    await _changes.close();
    await _catalogChanges.close();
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
      _checkCurrent(server);
      try {
        return await action(client);
      } on McpTransportException catch (error) {
        if (!_isCurrent(server)) rethrow;
        await _evict(server.id, client, error);
        final canRetry =
            !hasRetried &&
            (isIdempotent || error is McpSessionExpiredException);
        if (!canRetry) rethrow;
        hasRetried = true;
      }
    }
  }

  Future<McpClient> _clientFor(McpServer server) async {
    _checkCurrent(server);
    final id = server.id;
    final fingerprint = _fingerprint(server);
    final live = _live[id];
    if (live != null) {
      if (live.fingerprint == fingerprint) return live.client;
      await _drop(id);
      return _clientFor(server);
    }
    final pending = _pending[id];
    if (pending != null) {
      if (pending.fingerprint == fingerprint) return pending.future;
      await _drop(id);
      return _clientFor(server);
    }
    // 刚失败过的服务器在冷却期内直接报上次的错：发现每轮对话都会跑，不能
    // 每轮都为一个坏掉的服务器重新等一遍超时（或再拉一次进程）。
    final failure = _failures[id];
    if (failure != null) {
      if (failure.fingerprint == fingerprint &&
          _now().isBefore(failure.until)) {
        throw McpTransportException('${failure.message}（稍后自动重试）');
      }
      _failures.remove(id);
    }
    _checkCurrent(server);
    final entry = _PendingConnection(fingerprint);
    _pending[id] = entry;
    entry.future = _connect(server, entry);
    try {
      return await entry.future;
    } finally {
      if (identical(_pending[id], entry)) _pending.remove(id);
    }
  }

  Future<McpClient> _connect(McpServer server, _PendingConnection entry) async {
    final id = server.id;
    final fingerprint = entry.fingerprint;
    final generation = _generations[id] ?? 0;
    // 改名和禁用工具只改变路由，仍可复用握手。具体请求在发送前按完整配置复核。
    bool isCurrentConnection() {
      if (_isDisposed || !identical(_pending[id], entry)) return false;
      final configured = _desired ?? _configured;
      if (configured == null) return true;
      final current = configured[id];
      return current != null &&
          current.isActive &&
          _fingerprint(current) == fingerprint;
    }

    _discoveryErrors.remove(id);
    _setStatus(id, McpServerStatus.starting);
    try {
      final connector = _connectorFor(server);
      if (connector == null) {
        throw McpTransportException('不支持的 MCP 服务器类型: ${server.type.name}');
      }
      void onLog(String line) {
        final configured = _desired ?? _configured;
        final current = configured == null ? server : configured[id];
        if (!_isDisposed &&
            current != null &&
            (configured == null || current.isActive) &&
            (identical(current, server) ||
                _fingerprint(current) == fingerprint) &&
            (_generations[id] ?? 0) == generation) {
          _appendLog(id, line, current);
        }
      }

      final client = connector is CancellableMcpConnector
          ? await connector.connect(
              server,
              onLog: onLog,
              cancelSignal: entry.cancelSignal,
            )
          : await connector.connect(server, onLog: onLog);
      if (!isCurrentConnection()) {
        await client.close();
        throw const McpTransportException('MCP 服务器已停止');
      }
      final live = _LiveConnection(client, fingerprint, server);
      client.onToolsChanged = () {
        if (!identical(_live[id], live)) return;
        live.invalidateTools();
        _discoveries.remove(id);
        _discoveryRetryAt.remove(id);
        _discoveryErrors.remove(id);
        _changed(id);
      };
      _live[id] = live;
      _setStatus(id, McpServerStatus.running);
      // 连接意外断开（进程被杀、SSE 长连接中断）→ 剔除并标错误，下次调用重连。
      unawaited(
        client.closed.then((_) {
          if (!identical(_live[id]?.client, client)) return;
          _live.remove(id);
          if (live.tools != null) _changed(id);
          _setError(id, client.closeError ?? '连接已断开');
          unawaited(client.close());
        }),
      );
      return client;
    } on Object catch (error) {
      if (isCurrentConnection()) {
        final reason = _describe(error);
        _setError(
          id,
          error is McpRpcException ? 'initialize: $reason' : reason,
          server,
        );
        if (_reconnectCooldown > Duration.zero) {
          _failures[id] = _ConnectFailure(
            fingerprint,
            _now().add(_reconnectCooldown),
            redactMcpDiagnostic(server, reason),
          );
        }
      }
      rethrow;
    }
  }

  /// Closes [client] after it failed with [error]; the server is marked as
  /// errored unless a newer connection already replaced this one.
  Future<void> _evict(String id, McpClient client, Object error) async {
    if (identical(_live[id]?.client, client)) {
      if (_live.remove(id)?.tools != null) _changed(id);
      _setError(id, error);
    }
    await client.close();
  }

  /// Closes whatever is live or in flight for [id] without touching status.
  Future<void> _drop(String id) async {
    _discoveryRetryAt.remove(id);
    _discoveries.remove(id);
    _discoveryErrors.remove(id);
    final live = _live.remove(id);
    if (live?.tools != null) _changed(id);
    _generations[id] = (_generations[id] ?? 0) + 1;
    _failures.remove(id);
    _pending.remove(id)?.cancel();
    await live?.client.close();
  }

  void _appendLog(String id, String line, [McpServer? server]) {
    final queue = _logs.putIfAbsent(id, Queue.new);
    queue.addLast(_diagnostic(line, server));
    while (queue.length > kMcpLogMaxLines) {
      queue.removeFirst();
    }
    // 进程刷日志（如 npx 装依赖）时一秒能来几十行，逐行通知会让面板不停
    // 重建；攒一小段时间合并成一次。
    _dirtyLogs.add(id);
    _logNotifyTimer ??= Timer(const Duration(milliseconds: 100), () {
      _logNotifyTimer = null;
      final ids = _dirtyLogs.toList();
      _dirtyLogs.clear();
      ids.forEach(_notify);
    });
  }

  void _setStatus(String id, McpServerStatus status) {
    _status[id] = status;
    _errors.remove(id);
    _notify(id);
  }

  void _setError(String id, Object error, [McpServer? source]) {
    _status[id] = McpServerStatus.error;
    final server = source ?? (_desired ?? _configured)?[id];
    _errors[id] = _diagnostic(_describe(error), server);
    _notify(id);
  }

  static String _describe(Object error) => switch (error) {
    McpTransportException(:final message) => message,
    McpRpcException(:final message) => message,
    _ => '$error',
  };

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
  _LiveConnection(this.client, this.fingerprint, this.server);

  final McpServer server;

  final McpClient client;
  final String fingerprint;

  /// The unfiltered tool list fetched over this connection, with the server
  /// name it was built for; null until first fetched or after invalidation.
  List<McpDiscoveredTool>? tools;
  String? toolsServerName;
  int toolsVersion = 0;
  Future<List<McpDiscoveredTool>>? pendingTools;
  McpServer? pendingServer;
  List<McpDiscoveredTool>? rawTools;

  void invalidateTools() {
    pendingTools = null;
    rawTools = null;
    tools = null;
    toolsVersion++;
  }
}

class _ConnectFailure {
  const _ConnectFailure(this.fingerprint, this.until, this.message);

  final String fingerprint;
  final DateTime until;
  final String message;
}

class _PendingConnection {
  _PendingConnection(this.fingerprint);

  late final Future<McpClient> future;
  final String fingerprint;
  final _stop = Completer<void>();
  Future<void> get cancelSignal => _stop.future;
  void cancel() {
    if (!_stop.isCompleted) _stop.complete();
  }
}
