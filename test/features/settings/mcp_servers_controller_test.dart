import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:aetherlink_flutter/core/database/app_database.dart';
import 'package:aetherlink_flutter/core/database/database_provider.dart';
import 'package:aetherlink_flutter/app/di/app_settings_access.dart';
import 'package:aetherlink_flutter/app/di/mcp_connection_access.dart';
import 'package:aetherlink_flutter/features/chat/domain/repositories/chat_repository.dart';
import 'package:aetherlink_flutter/features/settings/application/mcp_servers_controller.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';
import 'package:aetherlink_flutter/shared/mcp_client/connection/mcp_connection_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// 只实现 KV 两个方法的假 ChatRepository（其余方法测试内不会被调用）。
class _FakeKvStore implements ChatRepository {
  final Map<String, String> values = {};
  int saves = 0;
  bool failReads = false;

  @override
  Future<String?> getSetting(String key) async {
    if (failReads) throw StateError('读取失败');
    return values[key];
  }

  @override
  Future<void> saveSetting(String key, String value) async {
    saves++;
    values[key] = value;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

McpServer _server(String id, String name, {bool isActive = false}) => McpServer(
  id: id,
  name: name,
  type: McpServerType.sse,
  isActive: isActive,
  baseUrl: 'https://example.com/mcp',
);

/// 对账可控的连接池：用来验证慢对账不阻塞后续配置写入。
class _SlowManager extends McpConnectionManager {
  _SlowManager() : super(connectors: const []);

  final gate = Completer<void>();
  int reconciles = 0;

  @override
  Future<void> reconcile(List<McpServer> servers) async {
    reconciles++;
    // 第一次是 build() 的基线；之后的提交对账全部挂起。
    if (reconciles > 1) await gate.future;
  }
}

void main() {
  late _FakeKvStore store;
  late ProviderContainer container;

  setUp(() {
    store = _FakeKvStore();
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        appSettingsStoreProvider.overrideWithValue(store),
        // 空 connectors：不支持任何服务器，reconcile 只记录配置基线。
        mcpConnectionManagerProvider.overrideWithValue(
          McpConnectionManager(connectors: const []),
        ),
      ],
    );
    addTearDown(container.dispose);
  });

  McpServers notifier() => container.read(mcpServersProvider.notifier);

  List<McpServer> stored() {
    final raw = store.values[kMcpServersSettingKey];
    if (raw == null) return const [];
    return (jsonDecode(raw) as List)
        .map((e) => McpServer.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  test('旧配置无迁移读取，修改另一台服务器不丢失旧绑定、权限或 httpStream', () async {
    final old = _server('old', 'legacy', isActive: true).copyWith(
      type: McpServerType.httpStream,
      workspaceId: 'ws',
      disabledTools: ['private'],
      toolPermissionOverrides: {'echo': 'confirm'},
    );
    store.values[kMcpServersSettingKey] = jsonEncode([old.toJson()]);
    expect(await container.read(mcpServersProvider.future), [old]);
    expect(store.saves, 0);
    await notifier().add(_server('new', 'new'));
    expect(stored().first, old);
  });

  test('损坏列表和重复 ID 不得在下一次写入时静默丢失', () async {
    final old = _server('dup', 'legacy').toJson();
    for (final raw in [
      jsonEncode([old, null]),
      jsonEncode([old, old]),
      '{}',
    ]) {
      store.values[kMcpServersSettingKey] = raw;
      container.invalidate(mcpServersProvider);
      await expectLater(
        notifier().add(_server('new', 'new')),
        throwsA(isA<FormatException>()),
      );
      expect(store.values[kMcpServersSettingKey], raw);
    }
    expect(store.saves, 0);
  });

  test('一次提交只保存一次配置', () async {
    await container.read(mcpServersProvider.future);
    final before = store.saves;
    await notifier().add(_server('mcp_1', 'a'));
    expect(store.saves - before, 1);
    expect(stored().map((s) => s.name), ['a']);
  });

  test('并发新增不同服务器都保留', () async {
    await container.read(mcpServersProvider.future);
    await Future.wait([
      notifier().add(_server('mcp_1', 'a')),
      notifier().add(_server('mcp_2', 'b')),
    ]);
    expect(stored().map((s) => s.name).toSet(), {'a', 'b'});
  });

  test('并发新增同名只有一个成功', () async {
    await container.read(mcpServersProvider.future);
    Future<String> addOnce(String id) => notifier()
        .commit((latest) {
          if (latest.any((s) => s.name == 'dup')) {
            throw const McpNameConflictException('已存在同名服务器「dup」');
          }
          return <McpServer>[...latest, _server(id, 'dup')];
        })
        .then((_) => 'ok', onError: (Object _) => 'conflict');

    final results = await Future.wait([addOnce('mcp_1'), addOnce('mcp_2')]);
    expect(results.where((r) => r == 'ok').length, 1);
    expect(stored(), hasLength(1));
  });

  test('审批后目标已变化时拒绝提交', () async {
    await container.read(mcpServersProvider.future);
    await notifier().add(_server('mcp_1', 'a'));
    final approved = stored().single;
    await notifier().toggleActive('mcp_1', isActive: true);
    await expectLater(
      notifier().commit((latest) => latest, expected: approved),
      throwsA(isA<McpConfigConflictException>()),
    );
  });

  test('读取失败时不写入，避免以空列表覆盖已有配置', () async {
    await container.read(mcpServersProvider.future);
    store.failReads = true;
    final before = store.saves;
    await expectLater(
      notifier().add(_server('mcp_1', 'a')),
      throwsA(isA<StateError>()),
    );
    expect(store.saves, before);
  });

  test('导入逐项报错、合格项一次保存', () async {
    await container.read(mcpServersProvider.future);
    final before = store.saves;
    final result = await notifier().importFromJson(
      jsonEncode({
        'mcpServers': {
          'good': {'url': 'https://example.com/mcp'},
          'bad': {'type': 'inMemory'},
        },
      }),
    );
    expect(result.imported, 1);
    expect(result.errors, hasLength(1));
    expect(store.saves - before, 1);
    expect(stored().map((s) => s.name), ['good']);
  });

  test('删除与启停走同一写入入口', () async {
    await container.read(mcpServersProvider.future);
    await notifier().add(_server('mcp_1', 'a'));
    await notifier().toggleActive('mcp_1', isActive: true);
    expect(stored().single.isActive, isTrue);
    await notifier().remove('mcp_1');
    expect(stored(), isEmpty);
  });

  test('设置页入口同样走统一校验', () async {
    await container.read(mcpServersProvider.future);
    await expectLater(
      notifier().add(
        _server('mcp_bad', 'bad').copyWith(baseUrl: 'ftp://example.com'),
      ),
      throwsA(isA<McpConfigInvalidException>()),
    );
    expect(stored(), isEmpty);
  });

  test('慢对账不阻塞后续配置写入', () async {
    final manager = _SlowManager();
    final slow = ProviderContainer(
      overrides: [
        appSettingsStoreProvider.overrideWithValue(store),
        mcpConnectionManagerProvider.overrideWithValue(manager),
      ],
    );
    addTearDown(slow.dispose);
    await slow.read(mcpServersProvider.future);

    final first = slow
        .read(mcpServersProvider.notifier)
        .add(_server('mcp_1', 'a'));
    await Future<void>.delayed(Duration.zero);
    final second = slow
        .read(mcpServersProvider.notifier)
        .add(_server('mcp_2', 'b'));
    await Future<void>.delayed(Duration.zero);

    // 第一个提交的对账还挂起，第二个提交的配置已经写入。
    expect(stored().map((s) => s.name).toSet(), {'a', 'b'});

    manager.gate.complete();
    await Future.wait([first, second]);
  });
}
