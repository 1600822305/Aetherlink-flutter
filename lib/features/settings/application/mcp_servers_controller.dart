import 'dart:convert';

import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'package:aetherlink_flutter/app/di/app_settings_access.dart';
import 'package:aetherlink_flutter/app/di/mcp_binding_access.dart';
import 'package:aetherlink_flutter/app/di/mcp_connection_access.dart';
import 'package:aetherlink_flutter/core/utils/id_generator.dart';
import 'package:aetherlink_flutter/features/settings/domain/mcp_config_validator.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';

part 'mcp_servers_controller.g.dart';

/// Storage key for the configured MCP server list (port of the web
/// `MCPServerStore`'s Dexie key `mcp_servers`). Persisted as a single JSON list
/// in the Drift key/value store, matching the web shape so configs round-trip.
const String kMcpServersSettingKey = 'mcp_servers';

/// Outcome of a JSON import: how many servers were added plus any per-server
/// `name: error` messages (mirrors the web `handleImportJson` partial result).
typedef McpImportResult = ({int imported, List<String> errors});

/// 写入前核对的目标与最新配置不一致：审批后目标被改过，必须重新确认。
class McpConfigConflictException implements Exception {
  const McpConfigConflictException(this.message);

  final String message;

  @override
  String toString() => message;
}

class McpReconcileException implements Exception {
  const McpReconcileException(this.committed);
  final List<McpServer> committed;
  @override
  String toString() => '配置已提交，连接对账失败，请检查状态';
}

/// 新增/改名后与已有服务器重名：并发新增同名时只有一个能成功。
class McpNameConflictException implements Exception {
  const McpNameConflictException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 配置未通过统一校验（设置页表单、JSON 导入与管理工具共用同一套规则）。
class McpConfigInvalidException implements Exception {
  const McpConfigInvalidException(this.message);

  final String message;

  @override
  String toString() => message;
}

// 数据损坏时等待用户修复，框架默认的连续重试会让每次发现都等待数十秒。
Duration? _retryRead(int count, Object error) =>
    error is FormatException || error is Error || count > 0
    ? null
    : const Duration(milliseconds: 200);

/// 全局配置沿用 mcp_servers JSON。所有变更由 commit 串行写入，提交后再对账。
@Riverpod(keepAlive: true, retry: _retryRead)
class McpServers extends _$McpServers {
  @override
  Future<List<McpServer>> build() async {
    final servers = await _readPersisted();
    // 让连接池记下初始配置，之后的每次变更才能对出差异。
    ref.read(mcpConnectionManagerProvider).setDesiredServers(servers);
    await ref.read(mcpConnectionManagerProvider).reconcile(servers);
    return servers;
  }

  /// 串行化短时的读-改-写：并发新增不同服务器都要保留，不能后写覆盖先写。
  Future<void> _queue = Future<void>.value();

  /// 对账与启动的独立串行链：按提交顺序交付配置快照，但不在写入队列里，
  /// 慢连接或进程启动不会拖住后续配置写入。
  Future<void> _reconcileQueue = Future<void>.value();

  Future<List<McpServer>> _readPersisted() async {
    final raw = await ref
        .read(appSettingsStoreProvider)
        .getSetting(kMcpServersSettingKey);
    return _decode(raw);
  }

  /// 统一的配置写入入口。
  ///
  /// [change] 收到最新配置并返回新列表；[expected] 是审批时看到的目标，
  /// 最新配置里同 ID 的记录与它不一致时抛 [McpConfigConflictException]，
  /// 由调用方重新展示差异并再次审批。[startIds] 在提交并对账后显式补启动
  /// （管理工具添加并启用时用），普通导入与冷启动保持按需连接。
  Future<List<McpServer>> commit(
    List<McpServer> Function(List<McpServer> latest) change, {
    McpServer? expected,
    List<String> startIds = const <String>[],
    McpBindingChange? binding,
    String? removeId,
    Set<String>? expectedReferences,
    bool bindingOnly = false,
    bool Function()? isCanceled,
  }) {
    final run = _queue.then((_) async {
      await future;
      Future<List<McpServer>> persist() async {
        if (isCanceled?.call() == true) throw const McpWriteCancelled();
        // 读取失败时直接抛错：不能用空列表覆盖已有配置。
        final latest = List<McpServer>.unmodifiable(await _readPersisted());
        if (expected != null) {
          final current = latest.where((s) => s.id == expected.id).firstOrNull;
          if (current == null || current != expected) {
            throw McpConfigConflictException(
              '服务器「${expected.name}」在审批后被修改，请重新确认后再执行',
            );
          }
        }
        final next = change(latest);
        if (bindingOnly || identical(next, latest)) return next;
        _checkIds(next);
        if (isCanceled?.call() == true) throw const McpWriteCancelled();
        await ref
            .read(appSettingsStoreProvider)
            .saveSetting(kMcpServersSettingKey, _encode(next));
        return next;
      }

      final next = binding != null || removeId != null
          ? await McpBindings(ref).commit(
              writeSettings: persist,
              binding: binding,
              removeId: removeId,
              expectedReferences: expectedReferences,
              isCanceled: isCanceled,
            )
          : await persist();
      if (!bindingOnly) {
        ref.read(mcpConnectionManagerProvider).setDesiredServers(next);
        state = AsyncData<List<McpServer>>(next);
      }
      return next;
    });
    _queue = run.then<void>((_) {}, onError: (_) {});

    // 连接生命周期在写入队列之外按提交顺序串行：配置变更到连接变更的唯一
    // 出口仍是 reconcile，但慢服务器不会阻塞其它配置操作。
    return run.then((next) {
      if (bindingOnly) return next;
      final settled = _reconcileQueue.then((_) async {
        final manager = ref.read(mcpConnectionManagerProvider);
        await manager.reconcile(next);
        for (final id in startIds) {
          await manager.ensureStarted(id);
        }
      });
      _reconcileQueue = settled.then<void>((_) {}, onError: (_) {});
      return settled.then(
        (_) => next,
        onError: (Object _) => throw McpReconcileException(next),
      );
    });
  }

  /// Appends a freshly-built server and persists (port of `MCPService.addServer`).
  Future<void> add(McpServer server) async {
    final validated = _validated(server);
    await commit((latest) {
      if (latest.any((s) => s.name == validated.name)) {
        throw const McpNameConflictException('已有同名服务器，请编辑已有配置或更换名称');
      }
      return [...latest, validated];
    });
  }

  /// Replaces the server sharing [server.id] and persists (port of
  /// `MCPService.updateServer`). Named [edit] to avoid `AsyncNotifier.update`.
  Future<void> edit(McpServer server, {McpServer? expected}) async {
    final validated = _validated(server);
    await commit((latest) {
      final old = latest.where((s) => s.id == validated.id).firstOrNull;
      if (old == null) {
        throw const McpConfigConflictException('服务器已删除，请重新选择');
      }
      if (old.name != validated.name &&
          latest.any((s) => s.name == validated.name)) {
        throw const McpNameConflictException('已有同名服务器，请更换名称');
      }
      return [for (final s in latest) s.id == validated.id ? validated : s];
    }, expected: expected);
  }

  /// 外部服务器不能通过改成内置名称绕过配置校验。
  McpServer _validated(McpServer server) {
    if (server.type == McpServerType.inMemory) return server;
    final validation = validateMcpServerConfig(
      id: server.id,
      name: server.name,
      config: mcpConfigViewOf(server),
      base: server,
      isActive: server.isActive,
      workspaceId: server.workspaceId,
    );
    final ok = validation.server;
    if (ok == null) throw McpConfigInvalidException(validation.summary);
    return ok;
  }

  /// Removes the server with [id] and persists (port of `MCPService.removeServer`).
  Future<Set<String>> references(String id) => McpBindings(ref).references(id);

  Future<void> remove(
    String id, {
    McpServer? expected,
    Set<String>? expectedReferences,
    bool Function()? isCanceled,
  }) async {
    await commit(
      (latest) => latest.where((s) => s.id != id).toList(),
      expected: expected,
      removeId: id,
      expectedReferences: expectedReferences,
      isCanceled: isCanceled,
    );
  }

  Future<void> setAttached(
    McpServer server,
    String profileId, {
    required bool attach,
    bool Function()? isCanceled,
  }) async {
    await commit(
      (latest) => latest,
      expected: server,
      bindingOnly: true,
      binding: (profileId: profileId, serverId: server.id, attach: attach),
      isCanceled: isCanceled,
    );
  }

  /// Flips a server's `isActive` and persists (port of `MCPService.toggleServer`).
  /// 开关直接驱动真实运行状态（见 [commit]）：stdio 启用即拉起子进程、
  /// 停用即结束进程；远程服务器停用时关掉活连接，启用后按需重连。
  /// 启动失败不回滚开关：状态/日志面板会显示 error，便于排查。
  Future<void> toggleActive(
    String id, {
    required bool isActive,
    McpServer? expected,
  }) async {
    await commit(
      (latest) => latest
          .map((s) => s.id == id ? s.copyWith(isActive: isActive) : s)
          .toList(),
      expected: expected,
    );
  }

  /// Adds a built-in server from the catalog, giving it a fresh id and turning
  /// it on (port of `MCPService.addBuiltinServer`, which defaults `isActive`
  /// to `true`). A no-op when a server with the same name is already added.
  Future<void> addBuiltin(McpServer builtin) async {
    await commit((latest) {
      if (latest.any((s) => s.name == builtin.name)) return latest;
      return <McpServer>[
        ...latest,
        builtin.copyWith(id: generateId('builtin'), isActive: true),
      ];
    });
  }

  /// Parses a `{ "mcpServers": { name: {...} } }` document (Claude-desktop
  /// shape) and appends every entry, persisting once. Mirrors the web
  /// `handleImportJson`: each server gets a fresh id, type inference and
  /// `isActive: false`; per-server failures are collected rather than aborting.
  /// 解析与校验与管理工具共用 [validateMcpServerConfig]。
  Future<McpImportResult> importFromJson(String raw) async {
    final decoded = jsonDecode(raw);
    final servers = decoded is Map<String, dynamic>
        ? decoded['mcpServers']
        : null;
    if (servers is! Map<String, dynamic>) {
      throw const FormatException('JSON 格式错误：缺少 mcpServers 字段');
    }

    final added = <McpServer>[];
    final errors = <String>[];
    servers.forEach((name, config) {
      try {
        if (config is! Map) {
          throw const FormatException('配置必须是对象');
        }
        final validation = validateMcpServerConfig(
          id: generateId('mcp'),
          name: name,
          config: config.map((k, v) => MapEntry(k.toString(), v)),
          isActive: false,
        );
        final server = validation.server;
        if (server == null) throw FormatException(validation.summary);
        added.add(server.copyWith(description: '从 JSON 导入：$name'));
      } catch (error) {
        errors.add('$name: $error');
      }
    });

    var imported = 0;
    if (added.isNotEmpty) {
      await commit((latest) {
        final names = latest.map((s) => s.name).toSet();
        final next = [...latest];
        for (final server in added) {
          if (!names.add(server.name)) {
            errors.add('${server.name}: 已有同名服务器');
            continue;
          }
          next.add(server);
          imported++;
        }
        return imported == 0 ? latest : next;
      });
    }
    return (imported: imported, errors: errors);
  }

  static String _encode(List<McpServer> servers) =>
      jsonEncode(servers.map((s) => s.toJson()).toList());

  static List<McpServer> _decode(String? raw) {
    if (raw == null || raw.isEmpty) return const <McpServer>[];
    final decoded = jsonDecode(raw);
    if (decoded is! List || decoded.any((s) => s is! Map<String, dynamic>)) {
      throw const FormatException('MCP 配置格式异常，已保留原始数据');
    }
    final servers = decoded
        .cast<Map<String, dynamic>>()
        .map(McpServer.fromJson)
        .toList();
    _checkIds(servers);
    return servers;
  }

  static void _checkIds(List<McpServer> servers) {
    final ids = <String>{};
    if (servers.any((s) => s.id.trim().isEmpty || !ids.add(s.id))) {
      throw const FormatException('MCP 服务器 ID 为空或重复，已保留原始数据');
    }
  }
}
