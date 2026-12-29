import 'dart:convert';

import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'package:aetherlink_flutter/app/di/mcp_binding_access.dart';
import 'package:aetherlink_flutter/app/di/mcp_servers_access.dart';
import 'package:aetherlink_flutter/app/di/media_generation_access.dart';
import 'package:aetherlink_flutter/app/di/media_model_access.dart';
import 'package:aetherlink_flutter/app/di/mcp_connection_access.dart';
import 'package:aetherlink_flutter/app/di/memory_access.dart';
import 'package:aetherlink_flutter/app/di/skills_access.dart';
import 'package:aetherlink_flutter/core/error/failure.dart';
import 'package:aetherlink_flutter/features/chat/application/tools/tool_routes.dart';
import 'package:aetherlink_flutter/features/chat/application/web_search_settings_controller.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/web_search_settings.dart';
import 'package:aetherlink_flutter/features/chat/domain/gateways/llm_cancel_token.dart';
import 'package:aetherlink_flutter/features/models/domain/current_model.dart';
import 'package:aetherlink_flutter/shared/domain/api_key_config.dart';
import 'package:aetherlink_flutter/shared/domain/api_key_manager.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_tool.dart';
import 'package:aetherlink_flutter/shared/domain/tool_invocation.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_exceptions.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_redaction.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_server_kind.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/builtin_tool_catalog.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/builtin_tools.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/file_editor_tools.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/read/file_read_delivery.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/knowledge/knowledge_tools.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/load_mcp_tools_tool.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/mcp_bridge_tool.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/pptx/pptx_tools.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/mcp_manage_approval.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/settings_tools.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/skill_read_tool.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/terminal/terminal_tools.dart';
import 'package:aetherlink_flutter/shared/services/web_search_service.dart';

/// Executes one tool call along its [ToolRoute]: built-ins run in-process,
/// external tools are dispatched to their server through
/// `McpConnectionManager`. Owned by the chat controller; both fields are
/// getter callbacks: the active assistant changes as the user switches topics,
/// and the controller's [Ref] object is replaced on every provider rebuild
/// (Riverpod 3 invalidates the previous build's Ref), so a Ref captured at
/// construction would throw once the controller rebuilds mid-turn.
class ChatToolExecutor {
  const ChatToolExecutor(
    this._refOf, {
    required String Function() assistantId,
    this.mcpTask,
    String Function()? sessionId,
  }) : _assistantId = assistantId,
       _sessionId = sessionId;

  final Ref Function() _refOf;
  final McpTaskContext? mcpTask;
  final String Function() _assistantId;

  /// 会话键（聊天话题 / 智能体任务 ID），用于 file-editor 的读取去重与
  /// 陈旧检测状态隔离；未提供时共享空串兜底会话。
  final String Function()? _sessionId;

  Ref get _ref => _refOf();

  String get _sessionKey => _sessionId?.call() ?? '';

  /// Executes one tool call along its [route]: a built-in runs in-process via
  /// [runBuiltinTool]; an external tool is dispatched to its server through
  /// `McpConnectionManager`. A remote failure becomes an error result (fed
  /// back to the model) rather than aborting the whole turn. [exposedName] is the
  /// model-facing name, checked against the current discovery snapshot.
  /// [onOutput]（命令类工具）每到一块 stdout/stderr 即回调，供 UI 实时展示。
  Future<McpToolResult> runTool(
    ToolRoute route,
    String exposedName,
    Map<String, Object?> args, {
    Future<void>? cancelSignal,
    bool Function()? isCanceled,
    ToolInvocation? invocation,
    FileReadDelivery? fileReads,
    void Function(String chunk)? onOutput,
    McpApprovalSnapshot? mcpApprovalSnapshot,
  }) async {
    switch (route) {
      case SettingsToolRoute():
        return await runSettingsTool(
          _ref,
          route.toolName,
          args,
          mcpApprovalSnapshot: mcpApprovalSnapshot,
          mcpTask: mcpTask,
          cancelSignal: cancelSignal,
          isCanceled: isCanceled,
        );
      case FileEditorToolRoute():
        return await runFileEditorTool(
          _ref,
          route.toolName,
          args,
          sessionKey: _sessionKey,
          delivery: fileReads,
          isCanceled: isCanceled,
        );
      case BuiltinToolRoute(:final serverName, :final env):
        return await runBuiltinTool(
              serverName,
              route.toolName,
              args,
              env: env,
              sessionKey: _sessionKey,
            ) ??
            McpToolResult('工具 $exposedName 无法在本地执行', isError: true);
      case RemoteToolRoute(:final server) || StdioToolRoute(:final server):
        try {
          bool canCall() =>
              _canDispatch(server, route.toolName, exposedName: exposedName);
          if ((mcpApprovalSnapshot != null &&
                  (mcpApprovalSnapshot.server != server ||
                      mcpApprovalSnapshot.externalTool != route.toolName)) ||
              !canCall() ||
              !await _canUse(server, toolName: route.toolName)) {
            return const McpToolResult(
              'MCP 路由已失效，请重新检查接入状态和工具清单',
              isError: true,
            );
          }
          return await _ref
              .read(mcpConnectionManagerProvider)
              .callTool(
                server,
                route.toolName,
                args,
                canCall: canCall,
                cancelSignal: cancelSignal,
              );
        } on McpCancelledException {
          return McpToolResult('工具 $exposedName 调用已取消', isError: true);
        } on Object catch (error) {
          return McpToolResult(
            '工具 $exposedName 调用失败: ${redactMcpDiagnostic(server, _errorMessage(error))}',
            isError: true,
          );
        }
      case SkillReadToolRoute():
        final skills = await _ref.read(skillsProvider.future);
        return executeReadSkill(skills, args);
      case McpToolsLoadToolRoute():
        return _runLoadMcpTools(args);
      case BridgeToolRoute():
        return _runBridgeTool(
          args,
          mcpApprovalSnapshot,
          cancelSignal,
          isCanceled,
        );
      case WebSearchToolRoute():
        return _runWebSearch(args);
      case MemorySearchToolRoute():
        return _runMemorySearch(args);
      case GenerateImageToolRoute():
        return _runGenerateImage(args, cancelSignal);
      case GenerateVideoToolRoute():
        return _runGenerateVideo(args, cancelSignal);
      case KnowledgeToolRoute():
        return await runKnowledgeTool(_ref, route.toolName, args);
      case TerminalToolRoute():
        return await runTerminalTool(
          _ref,
          route.toolName,
          args,
          cancelSignal: cancelSignal,
          isCanceled: isCanceled,
          invocation: invocation,
          onOutput: onOutput,
        );
      case PptxToolRoute():
        return await runPptxTool(_ref, route.toolName, args);
    }
  }

  bool _canDispatch(McpServer server, String toolName, {String? exposedName}) {
    final task = mcpTask;
    if (task != null &&
        (!task.loadedServerIds.contains(server.id) ||
            !McpBindings(_ref).isAttached(task.profileId, server.id))) {
      return false;
    }
    return _ref
            .read(mcpConnectionManagerProvider)
            .cachedTools(server)
            ?.any(
              (t) =>
                  t.toolName == toolName &&
                  (exposedName == null || t.definition.name == exposedName),
            ) ??
        false;
  }

  Future<bool> _canUse(McpServer server, {String? toolName}) async {
    if (!server.isActive ||
        !server.isExternal ||
        (toolName != null &&
            (server.disabledTools?.contains(toolName) ?? false))) {
      return false;
    }
    final task = mcpTask;
    if (task == null) {
      return !_ref.exists(mcpServersProvider) ||
          (_ref.read(mcpServersProvider).asData?.value.contains(server) ??
              false);
    }
    final profile = await McpBindings(_ref).profile(task.profileId);
    if (profile == null || !profile.mcpServerIds.contains(server.id)) {
      return false;
    }
    if (!(await _ref.read(mcpServersProvider.future)).contains(server)) {
      return false;
    }
    return toolName == null || _canDispatch(server, toolName);
  }

  /// Executes one `load_mcp_tools` call: locates the external MCP server and
  /// lists its tools as confirmation. 成功事件即激活记录（agent 侧扫描
  /// 事件流后下一轮注入该服务器的完整定义）；失败返回 error 结果不激活。
  Future<McpToolResult> _runLoadMcpTools(Map<String, Object?> args) async {
    final raw = args['server'] is String
        ? (args['server'] as String).trim()
        : '';
    if (raw.isEmpty) {
      return const McpToolResult(
        'load_mcp_tools 需要 server 参数（服务器名称或 id）',
        isError: true,
      );
    }
    final servers = await _ref.read(mcpServersProvider.future);
    final task = mcpTask;
    final profile = task == null
        ? null
        : await McpBindings(_ref).profile(task.profileId);
    final server = matchMcpServerByName([
      for (final s in servers)
        if (s.isExternal &&
            s.isActive &&
            (task == null || (profile?.mcpServerIds.contains(s.id) ?? false)))
          s,
    ], raw);
    if (server == null) {
      return McpToolResult(
        '未找到服务器 "$raw"（可装载清单见系统提示「外部 MCP 服务器」）',
        isError: true,
      );
    }
    try {
      final discovered = await _ref
          .read(mcpConnectionManagerProvider)
          .listTools(server);
      if (!await _canUse(server)) {
        return const McpToolResult('服务器接入或配置已变化，请重新装载', isError: true);
      }
      if (discovered.isEmpty) {
        return const McpToolResult('没有可用工具，请检查工具禁用状态', isError: true);
      }
      return McpToolResult(
        jsonEncode({
          'serverId': server.id,
          'name': server.name,
          'toolCount': discovered.length,
          'tools': [for (final t in discovered.take(40)) t.definition.name],
          'hint': '已装载，下一轮起可直接调用',
        }),
      );
    } on Object {
      return McpToolResult(
        '装载服务器「${server.name}」失败，请用 manage_mcp status 检查状态',
        isError: true,
      );
    }
  }

  /// Executes one `mcp_bridge` call — the port of `executeBridgeToolCall`.
  /// Dispatches by `action`: list every configured server, list one server's
  /// tools, or call a tool on a server (built-in run in-process, remote over a
  /// live connection). Errors become error results fed back to the model.
  Future<McpToolResult> _runBridgeTool(
    Map<String, Object?> args,
    McpApprovalSnapshot? snapshot,
    Future<void>? cancelSignal,
    bool Function()? isCanceled,
  ) async {
    final target = parseMcpBridgeArgs(args);
    if (target == null) {
      return const McpToolResult('Bridge 参数格式错误', isError: true);
    }
    final action = target.action;
    try {
      switch (action) {
        case 'list_servers':
          return await _bridgeListServers();
        case 'list_tools':
          return await _bridgeListTools(target.serverName);
        case 'call':
          return await _bridgeCallTool(
            target.serverName,
            target.toolName,
            target.arguments,
            snapshot,
            cancelSignal,
            isCanceled,
          );
        default:
          return McpToolResult(
            '未知操作: $action。支持的操作: list_servers, list_tools, call',
            isError: true,
          );
      }
    } on Object catch (error) {
      return McpToolResult(
        snapshot == null
            ? 'Bridge 执行失败，请检查服务器状态'
            : 'Bridge 执行失败: ${redactMcpDiagnostic(snapshot.server, _errorMessage(error))}',
        isError: true,
      );
    }
  }

  Future<McpToolResult> _bridgeListServers() async {
    final servers = await _ref.read(mcpServersProvider.future);
    if (servers.isEmpty) {
      return const McpToolResult('当前没有配置任何 MCP 服务器。请在设置中添加 MCP 服务器。');
    }
    final detail = jsonEncode([
      for (final s in servers)
        {
          'name': s.name,
          'id': s.id,
          'type': s.type.name,
          'isActive': s.isActive,
          'description': s.description ?? '',
        },
    ]);
    return McpToolResult('仅可调用已启用服务器，先用 list_tools 查看工具。\n$detail');
  }

  Future<McpToolResult> _bridgeListTools(String? serverName) async {
    if (serverName == null || serverName.isEmpty) {
      return const McpToolResult(
        'list_tools 需要提供 server 参数（服务器名称）',
        isError: true,
      );
    }
    final servers = await _ref.read(mcpServersProvider.future);
    final server = _findServerByName(servers, serverName);
    if (server == null) {
      final available = servers.map((s) => s.name).join(', ');
      return McpToolResult(
        '未找到服务器: "$serverName"。可用的服务器: ${available.isEmpty ? '无' : available}',
        isError: true,
      );
    }
    if (!server.isActive) {
      return McpToolResult(
        '服务器 "${server.name}" 未启用，请先在设置中启用该服务器',
        isError: true,
      );
    }
    try {
      if (server.isExternal && !await _canUse(server)) {
        return const McpToolResult('该服务器未接入当前任务', isError: true);
      }
      final tools = await _bridgeServerTools(server);
      if (tools.isEmpty) {
        return McpToolResult('服务器 "${server.name}" 没有提供任何工具。');
      }
      final detail = jsonEncode([
        for (final t in tools)
          {
            'name': t.name,
            'description': t.description,
            'parameters': t.inputSchema,
          },
      ]);
      return McpToolResult(
        '服务器 "${server.name}" 提供 ${tools.length} 个工具：\n$detail',
      );
    } on Object catch (error) {
      return McpToolResult(
        '获取服务器 "${server.name}" 的工具列表失败: ${redactMcpDiagnostic(server, _errorMessage(error))}',
        isError: true,
      );
    }
  }

  Future<McpToolResult> _bridgeCallTool(
    String? serverName,
    String? toolName,
    Map<String, Object?> toolArgs,
    McpApprovalSnapshot? snapshot,
    Future<void>? cancelSignal,
    bool Function()? isCanceled,
  ) async {
    if (serverName == null || serverName.isEmpty) {
      return const McpToolResult('call 需要提供 server 参数（服务器名称）', isError: true);
    }
    if (toolName == null || toolName.isEmpty) {
      return const McpToolResult('call 需要提供 tool 参数（工具名称）', isError: true);
    }
    final servers = await _ref.read(mcpServersProvider.future);
    // 模糊查找只用于浏览。调用必须与审批时解析的目标唯一匹配。
    final matches = servers.where((s) => s.name == serverName);
    if (matches.length != 1) {
      return const McpToolResult('请使用唯一完整的 MCP 服务器名称', isError: true);
    }
    final server = matches.single;
    if (!server.isActive) {
      return McpToolResult(
        '服务器 "${server.name}" 未启用，请先在设置中启用该服务器',
        isError: true,
      );
    }
    // 桥接按原始工具名直发，不经过发现层的过滤，禁用工具必须在执行前拦下。
    if (server.disabledTools?.contains(toolName) ?? false) {
      return McpToolResult(
        '工具 "$toolName" 已在服务器 "${server.name}" 上被禁用',
        isError: true,
      );
    }
    if (kRefDependentBuiltins.contains(server.name)) {
      if (server.name == kFileEditorServerName) {
        return await runFileEditorTool(
          _ref,
          toolName,
          toolArgs,
          sessionKey: _sessionKey,
        );
      }
      if (server.name == kKnowledgeServerName) {
        return await runKnowledgeTool(_ref, toolName, toolArgs);
      }
      if (server.name == kTerminalServerName) {
        return await runTerminalTool(_ref, toolName, toolArgs);
      }
      if (server.name == kPptxServerName) {
        return await runPptxTool(_ref, toolName, toolArgs);
      }
      return await runSettingsTool(
        _ref,
        toolName,
        toolArgs,
        mcpApprovalSnapshot: snapshot,
        mcpTask: mcpTask,
        cancelSignal: cancelSignal,
        isCanceled: isCanceled,
      );
    }
    if (kLocallyRunnableBuiltins.contains(server.name)) {
      return await runBuiltinTool(
            server.name,
            toolName,
            toolArgs,
            env: server.env,
            sessionKey: _sessionKey,
          ) ??
          McpToolResult('工具 $toolName 无法在本地执行', isError: true);
    }
    if (!server.isExternal) {
      return McpToolResult(
        '服务器 "${server.name}" 的工具无法通过 bridge 调用',
        isError: true,
      );
    }
    if (snapshot?.server != server || snapshot?.externalTool != toolName) {
      return const McpToolResult('MCP 审批目标已改变，请重新确认', isError: true);
    }
    if (!await _canUse(server, toolName: toolName)) {
      return const McpToolResult('该服务器未接入当前任务或工具未装载', isError: true);
    }
    final pool = _ref.read(mcpConnectionManagerProvider);
    if (mcpTask == null) await pool.listTools(server);
    if (!_canDispatch(server, toolName)) {
      return const McpToolResult('工具已不在可用清单，请重新查询', isError: true);
    }
    return pool.callTool(
      server,
      toolName,
      toolArgs,
      cancelSignal: cancelSignal,
      canCall: () => _canDispatch(server, toolName),
    );
  }

  /// The tools a server exposes for the bridge: built-ins use the static
  /// catalogue (minus `disabledTools`); external servers are discovered live.
  /// For external servers the original wire names are returned (not the
  /// function-call-safe exposed names) so `_bridgeCallTool` can pass them
  /// directly to the server.
  Future<List<McpToolDefinition>> _bridgeServerTools(McpServer server) async {
    if (kBuiltinMcpTools.containsKey(server.name)) {
      final disabled = server.disabledTools?.toSet() ?? const <String>{};
      return builtinToolsFor(
        server.name,
      ).where((t) => !disabled.contains(t.name)).toList();
    }
    if (server.isExternal) {
      final discovered = await _ref
          .read(mcpConnectionManagerProvider)
          .listTools(server);
      // Use original wire names (toolName) — not the function-call-safe
      // definition.name — so the bridge can dispatch them directly to the
      // server without a reverse mapping.
      return [
        for (final t in discovered)
          McpToolDefinition(
            name: t.toolName,
            description: t.definition.description,
            inputSchema: t.definition.inputSchema,
          ),
      ];
    }
    return const <McpToolDefinition>[];
  }

  /// Finds a server by name — exact → case-insensitive → substring, the port of
  /// the bridge's `findServerByName`.
  McpServer? _findServerByName(List<McpServer> servers, String name) {
    final lower = name.toLowerCase();
    return servers.where((s) => s.name == name).firstOrNull ??
        servers.where((s) => s.name.toLowerCase() == lower).firstOrNull ??
        servers.where((s) => s.name.toLowerCase().contains(lower)).firstOrNull;
  }

  /// Executes a `builtin_web_search` call by dispatching to the active search
  /// provider via [WebSearchService]. Reads persisted [WebSearchSettings] for
  /// provider config and defaults; per-call args can override maxResults etc.
  Future<McpToolResult> _runWebSearch(Map<String, Object?> args) async {
    final query = (args['query'] as String?)?.trim() ?? '';
    if (query.isEmpty) {
      return const McpToolResult('搜索关键词不能为空', isError: true);
    }
    final ws = _ref.read(webSearchSettingsControllerProvider);

    // Find the active provider config
    final config = ws.providers
        .where((p) => p.id == ws.activeProviderId && p.isEnabled)
        .firstOrNull;
    if (config == null) {
      return McpToolResult(
        '未找到活跃的搜索提供商 (${ws.activeProviderId})，请在设置中添加并启用一个搜索提供商',
        isError: true,
      );
    }

    final maxResults = (args['maxResults'] as num?)?.toInt() ?? ws.maxResults;
    final language = (args['language'] as String?) ?? ws.language;
    final categories = (args['categories'] as String?) ?? ws.categories;

    Future<McpToolResult> searchWith(SearchProviderConfig c) =>
        WebSearchService.search(
          config: c,
          query: query,
          maxResults: maxResults,
          timeout: ws.timeout,
          language: language,
          categories: categories,
        );

    // Multi-key load balancing + failover, mirroring the chat request layer
    // (`ChatController._streamInto`): with a pool each attempt strategy-selects
    // a usable key via [ApiKeyManager], a failed attempt fails over to the next
    // key, and per-key usage/status is persisted so the 多 Key 管理 stats
    // reflect real traffic. With no pool (or 单 Key 模式) this collapses to a
    // single attempt on the provider's own key.
    final keyPool = config.apiKeys;
    final keyConfig = config.keyManagement;
    final useKeyPool = keyPool.isNotEmpty && (keyConfig?.enabled ?? true);
    if (!useKeyPool) return searchWith(config);

    final keyManager = ApiKeyManager.instance;
    final keyStrategy = keyConfig?.strategy ?? 'round_robin';
    final workingKeys = List<ApiKeyConfig>.of(keyPool);
    final failedKeyIds = <String>{};
    final keyUpdates = <String, ApiKeyConfig>{};

    void persistKeyUpdates() {
      if (keyUpdates.isEmpty) return;
      _ref
          .read(webSearchSettingsControllerProvider.notifier)
          .mergeProviderApiKeys(config.id, keyUpdates.values.toList());
    }

    void recordKeyOutcome(int index, {required bool success, String? error}) {
      final updated = keyManager.updateKeyStatus(
        workingKeys[index],
        success: success,
        config: keyConfig,
        error: error,
      );
      workingKeys[index] = updated;
      keyUpdates[updated.id] = updated;
    }

    McpToolResult? lastResult;
    final hasSingleKeyFallback = config.apiKey.trim().isNotEmpty;
    // Every pool key gets at most one try per search, plus one trailing slot
    // for the single-key fallback when the whole pool is unusable.
    final maxAttempts = workingKeys.length + 1;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      final selected = keyManager.selectApiKey(
        workingKeys,
        keyStrategy,
        excludeIds: failedKeyIds,
        config: keyConfig,
      );
      if (selected == null) {
        // Pool exhausted — fall back to the provider's single key once.
        if (hasSingleKeyFallback) lastResult = await searchWith(config);
        break;
      }
      final index = workingKeys.indexWhere((k) => k.id == selected.id);
      final result = await searchWith(config.copyWith(apiKey: selected.key));
      recordKeyOutcome(
        index,
        success: !result.isError,
        error: result.isError ? result.text : null,
      );
      if (!result.isError) {
        persistKeyUpdates();
        return result;
      }
      lastResult = result;
      failedKeyIds.add(selected.id);
    }
    persistKeyUpdates();
    return lastResult ??
        const McpToolResult('没有可用的搜索 API Key（全部被禁用或处于冷却中）', isError: true);
  }

  /// Executes one `search_memory` call: retrieves the user's long-term memories
  /// most relevant to `query` (across global + this assistant's private bucket)
  /// via the memory seam. Best-effort — the seam returns a notice string rather
  /// than throwing when memory is off or nothing matches.
  Future<McpToolResult> _runMemorySearch(Map<String, Object?> args) async {
    final query = (args['query'] as String?)?.trim() ?? '';
    if (query.isEmpty) {
      return const McpToolResult('检索关键词不能为空', isError: true);
    }
    final limit = (args['limit'] as num?)?.toInt();
    final text = await searchChatMemories(
      _ref,
      assistantId: _assistantId(),
      query: query,
      limit: limit,
    );
    return McpToolResult(text);
  }

  LlmCancelToken? _mediaToken(Future<void>? cancelSignal) {
    if (cancelSignal == null) return null;
    final token = LlmCancelToken();
    cancelSignal.then((_) => token.cancel());
    return token;
  }

  /// Executes one `generate_image` call through the configured 绘画模型 slot
  /// (设置 → 辅助模型 → 媒体) — the port of Cherry Studio's `PaintingTool`
  /// backend. The slot is validated the same way as the direct 图像生成 send
  /// path: a missing / disabled / capability-mismatched slot is an explicit
  /// error result, never a silent fallback to the chat model.
  Future<McpToolResult> _runGenerateImage(
    Map<String, Object?> args,
    Future<void>? cancelSignal,
  ) async {
    final prompt = (args['prompt'] as String?)?.trim() ?? '';
    if (prompt.isEmpty) {
      return const McpToolResult('generate_image 需要 prompt 参数', isError: true);
    }
    final current = await _ref.read(appMediaImageModelProvider.future);
    final effective = current == null ? null : effectiveModelFor(current);
    if (effective == null) {
      return const McpToolResult(
        '未配置绘画模型或已失效。请引导用户到 设置 → 辅助模型 → 媒体 '
        '选择支持图像生成的模型。',
        isError: true,
      );
    }
    try {
      final urls = await _ref
          .read(appMediaGenerationGatewayProvider)
          .generateImages(
            model: effective,
            prompt: prompt,
            cancelToken: _mediaToken(cancelSignal),
          );
      if (urls.isEmpty) {
        return const McpToolResult('生成完成但没有返回图片', isError: true);
      }
      return McpToolResult('已生成 ${urls.length} 张图片并展示在对话中。', imageUrls: urls);
    } on Object catch (error) {
      return McpToolResult('生成图片失败: ${_errorMessage(error)}', isError: true);
    }
  }

  /// Executes one `generate_video` call through the configured 视频生成 slot —
  /// same contract as [_runGenerateImage]: missing/invalid slot is an explicit
  /// error result, never a silent fallback to the chat model.
  Future<McpToolResult> _runGenerateVideo(
    Map<String, Object?> args,
    Future<void>? cancelSignal,
  ) async {
    final prompt = (args['prompt'] as String?)?.trim() ?? '';
    if (prompt.isEmpty) {
      return const McpToolResult('generate_video 需要 prompt 参数', isError: true);
    }
    final current = await _ref.read(appMediaVideoModelProvider.future);
    final effective = current == null ? null : effectiveModelFor(current);
    if (effective == null) {
      return const McpToolResult(
        '未配置视频生成模型或已失效。请引导用户到 设置 → 辅助模型 → 媒体 '
        '选择支持视频生成的模型。',
        isError: true,
      );
    }
    try {
      final url = await _ref
          .read(appMediaGenerationGatewayProvider)
          .generateVideo(
            model: effective,
            prompt: prompt,
            cancelToken: _mediaToken(cancelSignal),
          );
      return McpToolResult('已生成视频并展示在对话中。', videoUrls: [url]);
    } on Object catch (error) {
      return McpToolResult('生成视频失败: ${_errorMessage(error)}', isError: true);
    }
  }

  String _errorMessage(Object error) {
    if (error is Failure) return error.message;
    return error.toString();
  }
}
