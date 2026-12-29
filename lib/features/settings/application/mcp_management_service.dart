import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/app/di/mcp_binding_access.dart';
import 'package:aetherlink_flutter/features/settings/application/mcp_servers_controller.dart';
import 'package:aetherlink_flutter/features/settings/domain/mcp_config_validator.dart';
import 'package:aetherlink_flutter/shared/config/builtin_mcp_servers.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/mcp_manage_result.dart';

/// `manage_mcp` 的配置变更用例：定位目标、校验、一次提交，并把持久层异常
/// 翻译成结构化错误码。运行环境选择与结果脱敏在工具层（需要工作区与
/// 连接池，跨 feature 组合走 `app/di`）。
class McpManagementService {
  McpManagementService(this._ref, {this.isCanceled});
  final bool Function()? isCanceled;

  final Ref _ref;

  McpServers get _notifier => _ref.read(mcpServersProvider.notifier);

  /// `manage_mcp` 的管辖范围：外部服务器。内置/助手类（inMemory 与
  /// `@aether/*` 名称）与外部配置同住一个存储，但由设置页管理，不能在这里
  /// 被列出或被修改。
  static List<McpServer> externalOf(List<McpServer> all) => all
      .where(
        (s) =>
            s.type != McpServerType.inMemory && !isBuiltinMcpServerName(s.name),
      )
      .toList();

  Future<List<McpServer>> listExternal() async =>
      externalOf(await _ref.read(mcpServersProvider.future));

  /// 定位目标：优先稳定 ID；名称只接受唯一精确匹配；同时给出两者时必须
  /// 指向同一对象。重名、冲突或目标变化时拒绝修改，提示重新列出服务器。
  static ({McpServer? server, McpManageError? error}) locate(
    List<McpServer> servers, {
    String? id,
    String? name,
  }) {
    if (id == null && name == null) {
      return (
        server: null,
        error: const McpManageError(
          code: McpManageErrorCode.invalidConfig,
          message: '需要 id 或 name 定位服务器（用 list 查看现有列表）',
          stage: McpManageStage.parse,
        ),
      );
    }

    McpServer? byId;
    if (id != null) {
      byId = servers.where((s) => s.id == id).firstOrNull;
      if (byId == null) {
        return (
          server: null,
          error: McpManageError(
            code: McpManageErrorCode.serverNotFound,
            message: '未找到 id 为「$id」的服务器（用 list 查看现有列表）',
          ),
        );
      }
    }

    if (name != null) {
      final matches = servers.where((s) => s.name == name).toList();
      if (matches.length > 1) {
        return (
          server: null,
          error: McpManageError(
            code: McpManageErrorCode.ambiguousTarget,
            message: '名称「$name」不唯一，请改用 id 定位',
          ),
        );
      }
      final byName = matches.firstOrNull;
      if (byName == null) {
        return (
          server: null,
          error: McpManageError(
            code: McpManageErrorCode.serverNotFound,
            message: '未找到名称为「$name」的服务器（用 list 查看现有列表）',
          ),
        );
      }
      if (byId != null && byId.id != byName.id) {
        return (
          server: null,
          error: const McpManageError(
            code: McpManageErrorCode.ambiguousTarget,
            message: 'id 与 name 指向不同服务器，请只给出一个',
          ),
        );
      }
      return (server: byName, error: null);
    }

    return (server: byId, error: null);
  }

  /// 一次提交新增（配置 + 启用状态），提交后按需补启动。
  Future<({McpServer? server, McpManageError? error})> add(
    McpServer server, {
    required bool startWhenEnabled,
    String? attachProfileId,
  }) async {
    // 先读一次最新配置：读取失败时不进入写入路径，避免以不完整状态提交；
    // commit 内仍会再核对一次，并发下同名只有一个成功。
    await listExternal();
    try {
      final next = await _notifier.commit(
        (latest) {
          if (latest.any((s) => s.name == server.name)) {
            throw McpNameConflictException('已存在同名服务器「${server.name}」');
          }
          return <McpServer>[...latest, server];
        },
        binding: attachProfileId == null
            ? null
            : (serverId: server.id, profileId: attachProfileId, attach: true),
        isCanceled: isCanceled,
        startIds: server.isActive && startWhenEnabled
            ? <String>[server.id]
            : const <String>[],
      );
      return (
        server: next.where((s) => s.id == server.id).firstOrNull ?? server,
        error: null,
      );
    } on McpNameConflictException catch (error) {
      return (
        server: null,
        error: McpManageError(
          code: McpManageErrorCode.nameConflict,
          message: '${error.message}；如需修改请用 update（保留 ID）',
          stage: McpManageStage.persist,
        ),
      );
    } on Object catch (failure) {
      if (failure is McpWriteCancelled ||
          failure is McpBindingConflict ||
          failure is McpReconcileException) {
        rethrow;
      }
      return (
        server: null,
        error: const McpManageError(
          code: McpManageErrorCode.persistenceFailed,
          message: '保存配置失败，请检查本地存储',
          stage: McpManageStage.persist,
          retryable: true,
        ),
      );
    }
  }

  /// 局部更新：保留 ID、档案引用、禁用工具与未指定字段；目标变更且未显式
  /// 给出凭据时清空旧凭据（[credentialsDropped] 供结果提示用户重新提供）。
  Future<({McpServer? server, McpManageError? error, bool credentialsDropped})>
  update({
    required McpServer current,
    required Map<String, Object?> patch,
    String? name,
    bool applyWorkspace = false,
    String? workspaceId,
  }) async {
    final merged = mergeMcpConfigView(mcpConfigViewOf(current), patch);
    var config = merged.config;
    var credentialsDropped = merged.credentialsDropped;
    // 换执行环境等同于换目标：旧 env 不应自动发给新主机，patch 给出的 env
    // 视为新环境的全量凭据，不与旧键合并。
    final nextWorkspaceId = applyWorkspace ? workspaceId : current.workspaceId;
    if (mcpRunEnvironmentChanged(current, nextWorkspaceId)) {
      final scoped = targetScopedSecret(patch['env']);
      if (scoped == null && config['env'] != null) credentialsDropped = true;
      config = Map<String, Object?>.of(config)..['env'] = scoped;
    }

    final validation = validateMcpServerConfig(
      id: current.id,
      name: name ?? current.name,
      config: config,
      base: current,
      workspaceId: nextWorkspaceId,
    );
    final next = validation.server;
    if (next == null) {
      return (
        server: null,
        error: McpManageError(
          code: McpManageErrorCode.invalidConfig,
          message: validation.summary,
          stage: McpManageStage.validate,
        ),
        credentialsDropped: false,
      );
    }

    try {
      final committed = await _notifier.commit(
        (latest) {
          if (latest.any((s) => s.name == next.name && s.id != next.id)) {
            throw McpNameConflictException('已存在同名服务器「${next.name}」');
          }
          return latest.map((s) => s.id == next.id ? next : s).toList();
        },
        expected: current,
        isCanceled: isCanceled,
      );
      return (
        server: committed.where((s) => s.id == next.id).firstOrNull ?? next,
        error: null,
        credentialsDropped: credentialsDropped,
      );
    } on McpNameConflictException catch (error) {
      return (
        server: null,
        error: McpManageError(
          code: McpManageErrorCode.nameConflict,
          message: error.message,
          stage: McpManageStage.persist,
        ),
        credentialsDropped: false,
      );
    } on McpConfigConflictException catch (error) {
      return (
        server: null,
        error: McpManageError(
          code: McpManageErrorCode.configConflict,
          message: error.message,
          stage: McpManageStage.persist,
        ),
        credentialsDropped: false,
      );
    } on Object catch (failure) {
      if (failure is McpWriteCancelled ||
          failure is McpBindingConflict ||
          failure is McpReconcileException) {
        rethrow;
      }
      return (
        server: null,
        error: const McpManageError(
          code: McpManageErrorCode.persistenceFailed,
          message: '保存配置失败，请检查本地存储',
          stage: McpManageStage.persist,
          retryable: true,
        ),
        credentialsDropped: false,
      );
    }
  }

  /// 设置全局启用状态（影响所有使用者）。
  Future<({McpServer? server, McpManageError? error})> setActive(
    McpServer current, {
    required bool isActive,
  }) async {
    if (current.isActive == isActive) return (server: current, error: null);
    try {
      final next = await _notifier.commit(
        (latest) => latest
            .map((s) => s.id == current.id ? s.copyWith(isActive: isActive) : s)
            .toList(),
        expected: current,
        isCanceled: isCanceled,
      );
      return (
        server: next.where((s) => s.id == current.id).firstOrNull,
        error: null,
      );
    } on McpConfigConflictException catch (error) {
      return (
        server: null,
        error: McpManageError(
          code: McpManageErrorCode.configConflict,
          message: error.message,
          stage: McpManageStage.persist,
        ),
      );
    } on Object catch (failure) {
      if (failure is McpWriteCancelled ||
          failure is McpBindingConflict ||
          failure is McpReconcileException) {
        rethrow;
      }
      return (
        server: null,
        error: const McpManageError(
          code: McpManageErrorCode.persistenceFailed,
          message: '保存配置失败，请检查本地存储',
          stage: McpManageStage.persist,
          retryable: true,
        ),
      );
    }
  }

  Future<void> setAttached(
    McpServer server,
    String profileId, {
    required bool attach,
  }) => _notifier.setAttached(
    server,
    profileId,
    attach: attach,
    isCanceled: isCanceled,
  );

  Future<({McpServer? server, McpManageError? error})> remove(
    McpServer current, {
    required Set<String> expectedReferences,
  }) async {
    try {
      await _notifier.remove(
        current.id,
        expected: current,
        expectedReferences: expectedReferences,
        isCanceled: isCanceled,
      );
      return (server: current, error: null);
    } on McpConfigConflictException catch (error) {
      return (
        server: null,
        error: McpManageError(
          code: McpManageErrorCode.configConflict,
          message: error.message,
          stage: McpManageStage.persist,
        ),
      );
    } on Object catch (failure) {
      if (failure is McpWriteCancelled ||
          failure is McpBindingConflict ||
          failure is McpReconcileException) {
        rethrow;
      }
      return (
        server: null,
        error: const McpManageError(
          code: McpManageErrorCode.persistenceFailed,
          message: '删除失败，请检查本地存储',
          stage: McpManageStage.persist,
          retryable: true,
        ),
      );
    }
  }
}
