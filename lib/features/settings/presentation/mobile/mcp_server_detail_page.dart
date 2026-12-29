import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/app/di/mcp_connection_access.dart';
import 'package:aetherlink_flutter/app/di/mcp_status_access.dart';
import 'package:aetherlink_flutter/app/router/app_router.dart';
import 'package:aetherlink_flutter/features/settings/application/mcp_servers_controller.dart';
import 'package:aetherlink_flutter/features/settings/presentation/mobile/mcp_credential_dialog.dart';
import 'package:aetherlink_flutter/features/settings/presentation/mobile/mcp_server_delete_dialog.dart';
import 'package:aetherlink_flutter/features/settings/domain/mcp_config_validator.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/mcp_manage_diagnostics.dart';
import 'package:aetherlink_flutter/shared/mcp_client/connection/mcp_connection_manager.dart';
import 'package:aetherlink_flutter/features/settings/presentation/widgets/mcp_server_switch.dart';
import 'package:aetherlink_flutter/features/settings/presentation/widgets/model_settings_widgets.dart';
import 'package:aetherlink_flutter/shared/widgets/mcp_server_status.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_tool.dart';
import 'package:aetherlink_flutter/shared/mcp_client/process/command_line.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/builtin_tool_catalog.dart';
import 'package:aetherlink_flutter/shared/widgets/app_select_field.dart';
import 'package:aetherlink_flutter/shared/widgets/app_toast.dart';

/// The human-readable label for an MCP server [type], ported from the web
/// `getServerTypeLabel` / `serverTypes` i18n. Shared by the settings list rows
/// and this detail page.
String mcpServerTypeLabel(McpServerType type) => switch (type) {
  McpServerType.sse => 'SSE',
  McpServerType.streamableHttp => 'Streamable HTTP',
  McpServerType.httpStream => 'HTTP Stream（旧版）',
  McpServerType.stdio => 'stdio',
  McpServerType.inMemory => '内置服务器',
};

/// The "MCP 服务器详情" page (设置 → MCP 服务器 → a server), a port of
/// `src/pages/Settings/MCPServerDetail.tsx`.
///
/// Edits the persisted [McpServer] config — 基本信息 (启用 / 名称 / 类型 /
/// URL·命令·参数 / 描述 / 超时) plus the 高级设置 请求头 / 环境变量 key-value
/// editors — committing through [McpServers.edit]. Built-in servers list their
/// static tool catalog (`builtin_tool_catalog.dart`) under 可用工具; remote
/// (sse / streamableHttp) servers discover their tools over a live connection —
/// the 测试 button opens one through the remote MCP connection pool (via the
/// `app/di` re-export) and lists what `tools/list` returns.
class McpServerDetailPage extends ConsumerStatefulWidget {
  const McpServerDetailPage({required this.serverId, super.key});

  final String serverId;

  @override
  ConsumerState<McpServerDetailPage> createState() =>
      _McpServerDetailPageState();
}

class _McpServerDetailPageState extends ConsumerState<McpServerDetailPage> {
  McpServer? _server;

  final _name = TextEditingController();
  final _baseUrl = TextEditingController();
  final _command = TextEditingController();
  final _args = TextEditingController();
  final _description = TextEditingController();
  final _timeout = TextEditingController();

  McpServerType _type = McpServerType.sse;
  List<_KvPair> _headers = const [];
  List<_KvPair> _env = const [];

  // 测试连接 (remote servers): the tools discovered on the last successful run,
  // the in-flight flag, and the last error.
  List<McpToolDefinition>? _discovered;
  Completer<void>? _cancelTest;
  bool get _testing => _cancelTest != null;

  void _clearDraftResult() {
    _cancelTest?.complete();
    _cancelTest = null;
    _testError = null;
    _discovered = null;
  }

  void _onDraftChanged(String _) {
    if (_testing || _testError != null || _discovered != null) {
      setState(_clearDraftResult);
    }
  }

  String? _testError;

  @override
  void initState() {
    super.initState();
    final found = _find(
      ref.read(mcpServersProvider).asData?.value ?? const <McpServer>[],
      widget.serverId,
    );
    if (found != null) _hydrate(found);
  }

  void _hydrate(McpServer server) {
    _server = server;
    _name.text = server.name;
    _baseUrl.text = server.baseUrl ?? '';
    _command.text = server.command ?? '';
    _args.text = joinCommandLine(server.args ?? const <String>[]);
    _description.text = server.description ?? '';
    _timeout.text = (server.timeout ?? 60).toString();
    _type = server.type;
    _headers = _pairsFrom(server.headers);
    _env = _pairsFrom(server.env);
  }

  @override
  void dispose() {
    _cancelTest?.complete();
    _name.dispose();
    _baseUrl.dispose();
    _command.dispose();
    _args.dispose();
    _description.dispose();
    _timeout.dispose();
    for (final pair in [..._headers, ..._env]) {
      pair.dispose();
    }
    super.dispose();
  }

  static McpServer? _find(List<McpServer> servers, String id) {
    for (final server in servers) {
      if (server.id == id) return server;
    }
    return null;
  }

  static List<_KvPair> _pairsFrom(Map<String, String>? map) =>
      (map ?? const <String, String>{}).entries
          .map((e) => _KvPair(key: e.key, value: e.value))
          .toList();

  static Map<String, String> _mapFrom(List<_KvPair> pairs) => {
    for (final pair in pairs)
      if (pair.key.text.trim().isNotEmpty)
        pair.key.text.trim(): pair.value.text,
  };

  bool get _isHttp =>
      _type == McpServerType.sse ||
      _type == McpServerType.streamableHttp ||
      _type == McpServerType.httpStream;

  Future<void> _save() async {
    final base = _server;
    if (base == null) return;
    final argsText = _args.text.trim();
    final isStdio = _type == McpServerType.stdio;
    final updated = base.copyWith(
      name: _name.text.trim(),
      type: _type,
      // 切换类型时清掉另一侧的传输字段：统一校验拒绝 command 与 url 并存。
      baseUrl: _isHttp ? _baseUrl.text.trim() : null,
      command: isStdio ? _command.text.trim() : null,
      args: isStdio
          ? (argsText.isEmpty ? <String>[] : splitCommandLine(argsText))
          : null,
      description: _description.text.trim(),
      timeout: _timeout.text.trim().isEmpty
          ? 60
          : int.tryParse(_timeout.text.trim()) ?? 0,
      headers: isStdio ? null : _mapFrom(_headers),
      env: _isHttp ? null : _mapFrom(_env),
      workspaceId: isStdio ? base.workspaceId : null,
      cwd: isStdio ? base.cwd : null,
    );
    if (!await confirmMcpCredentialTransfer(context, base, updated) ||
        !mounted) {
      return;
    }
    try {
      await ref.read(mcpServersProvider.notifier).edit(updated, expected: base);
    } on Object catch (error) {
      if (!mounted) return;
      _toast('保存失败：$error');
      return;
    }
    if (!mounted) return;
    setState(() {
      _server = _find(
        ref.read(mcpServersProvider).asData?.value ?? const [],
        widget.serverId,
      );
      _clearDraftResult();
      if (base.type != updated.type) {
        final unused = isStdio ? _headers : _env;
        for (final pair in unused) {
          pair.dispose();
        }
        unused.clear();
      }
    });
    _toast('保存成功');
  }

  /// Opens a live connection to the server using the *current* form values
  /// (URL / 类型 / 请求头 / 超时, no save required) and runs `tools/list`,
  /// surfacing the discovered tools — the real connection behind the 测试 button.
  /// The temporary connection is closed after the test to avoid leaking orphaned
  /// clients in the global pool (the snapshot may differ from the saved config).
  Future<void> _testConnection() async {
    final base = _server;
    if (base == null || !_isHttp) return;
    final url = _baseUrl.text.trim();
    if (url.isEmpty) {
      _toast('请先填写服务器 URL');
      return;
    }
    final validated = validateMcpServerConfig(
      id: base.id,
      name: _name.text.trim(),
      config: {
        'type': _type.name,
        'url': url,
        'headers': _mapFrom(_headers),
        'timeout': _timeout.text.trim().isEmpty ? 60 : _timeout.text.trim(),
      },
      base: base,
    );
    final snapshot = validated.server;
    if (snapshot == null) {
      _toast(validated.summary);
      return;
    }
    if (!await confirmMcpCredentialTransfer(context, base, snapshot) ||
        !mounted) {
      return;
    }
    final cancel = Completer<void>();
    setState(() {
      _clearDraftResult();
      _cancelTest = cancel;
    });
    final manager = ref.read(mcpConnectionManagerProvider);
    try {
      final tools = (await manager.probe(
        snapshot,
        isolated: true,
        cancelSignal: cancel.future,
      )).tools;
      if (!mounted || cancel.isCompleted) return;
      setState(() {
        _discovered = [
          for (final tool in tools) tool.withName(tool.toolName).definition,
        ];
        _cancelTest = null;
      });
      _toast('连接成功，找到 ${tools.length} 个工具');
    } on Object catch (error) {
      if (!mounted || cancel.isCompleted) return;
      final issue = error is McpProbeFailure
          ? mcpDiagnosticError(error.cause, error.stage)
          : null;
      final message = issue?.message ?? '测试未完成，请检查服务器配置';
      setState(() {
        _cancelTest = null;
        _testError = message;
      });
      _toast(message);
    }
  }

  Future<void> _delete() async {
    final base = _server;
    if (base == null) return;
    final deleted = await confirmMcpServerDeletion(
      context,
      ref.read(mcpServersProvider.notifier),
      base,
    );
    if (!mounted || !deleted) return;
    context.canPop() ? context.pop() : context.go(AppRouter.mcpServerPath);
  }

  void _toast(String message) {
    AppToast.info(context, message);
  }

  @override
  Widget build(BuildContext context) {
    final server = _find(
      ref.watch(mcpServersProvider).asData?.value ?? const [],
      widget.serverId,
    );
    if (_server == null && server != null) _hydrate(server);
    if (server == null) {
      return Scaffold(
        appBar: ModelSettingsAppBar(
          title: 'MCP 服务器详情',
          onBack: () => context.canPop()
              ? context.pop()
              : context.go(AppRouter.mcpServerPath),
        ),
        body: const Center(child: Text('未找到该服务器')),
      );
    }

    if (_server!.copyWith(isActive: server.isActive) == server) {
      _server = server;
    }
    return Scaffold(
      appBar: ModelSettingsAppBar(
        title: 'MCP 服务器详情',
        onBack: () => context.canPop()
            ? context.pop()
            : context.go(AppRouter.mcpServerPath),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ModelTonalButton(
              label: '保存',
              icon: LucideIcons.save,
              onPressed: _save,
            ),
          ),
        ],
      ),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          16,
          16,
          16,
          16 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          if (server.type != McpServerType.inMemory) ...[
            ModelSettingsCard(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Expanded(child: McpStatusLine(server)),
                  McpServerActions(server),
                ],
              ),
            ),
            const SizedBox(height: 16),
          ],
          _basicInfoCard(context, server),
          const SizedBox(height: 16),
          _advancedCard(context),
          const SizedBox(height: 16),
          _toolsCard(context, server),
          const SizedBox(height: 16),
          _dangerCard(context),
        ],
      ),
    );
  }

  Widget _basicInfoCard(BuildContext context, McpServer server) {
    final theme = Theme.of(context);
    return ModelSettingsCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionTitle(context, LucideIcons.settings, '基本信息'),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Text(
                  '启用服务器',
                  style: theme.textTheme.bodyMedium?.copyWith(fontSize: 14),
                ),
              ),
              McpServerSwitch(server),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _name,
            onChanged: _onDraftChanged,
            decoration: const InputDecoration(
              labelText: '服务器名称',
              isDense: true,
            ),
          ),
          const SizedBox(height: 16),
          AppSelectField<McpServerType>(
            label: '服务器类型',
            value: _type,
            options: [
              for (final t in <McpServerType>[
                McpServerType.sse,
                McpServerType.streamableHttp,
                if (_type == McpServerType.inMemory) McpServerType.inMemory,
                McpServerType.stdio,
                // httpStream is deprecated (no longer offered for new servers),
                // but keep it selectable when an existing config already uses it.
                if (_type == McpServerType.httpStream) McpServerType.httpStream,
              ])
                AppSelectOption<McpServerType>(
                  value: t,
                  label: mcpServerTypeLabel(t),
                ),
            ],
            onChanged: (v) => setState(() {
              _clearDraftResult();
              _type = v;
            }),
          ),
          if (_isHttp) ...[
            const SizedBox(height: 16),
            TextField(
              controller: _baseUrl,
              onChanged: _onDraftChanged,
              decoration: const InputDecoration(
                labelText: '服务器 URL',
                hintText: 'https://example.com/mcp',
                isDense: true,
              ),
            ),
          ],
          if (_type == McpServerType.stdio) ...[
            const SizedBox(height: 16),
            TextField(
              controller: _command,
              decoration: const InputDecoration(
                labelText: '命令',
                hintText: 'npx, node, python, uvx...',
                helperText: '要执行的命令程序，如 npx、node、python 等',
                isDense: true,
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _args,
              decoration: const InputDecoration(
                labelText: '命令参数',
                hintText: '-y @anthropic/mcp-server-fetch',
                helperText: '命令参数，用空格分隔',
                isDense: true,
              ),
            ),
          ],
          const SizedBox(height: 16),
          TextField(
            controller: _description,
            minLines: 2,
            maxLines: 4,
            decoration: const InputDecoration(
              labelText: '描述',
              alignLabelWithHint: true,
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _timeout,
            onChanged: _onDraftChanged,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: '超时时间（秒）',
              isDense: true,
            ),
          ),
        ],
      ),
    );
  }

  Widget _advancedCard(BuildContext context) {
    final theme = Theme.of(context);
    return ModelSettingsCard(
      padding: EdgeInsets.zero,
      child: Theme(
        data: theme.copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: 16),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          title: Row(
            children: [
              Icon(
                LucideIcons.wrench,
                size: 18,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: 8),
              Text(
                '高级设置',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          children: [
            if (_type != McpServerType.stdio)
              _kvEditor(
                context,
                label: '自定义请求头',
                pairs: _headers,
                keyHint: '如 Authorization',
                valueHint: '如 Bearer xxxxxx',
                addLabel: '添加请求头',
                onChanged: (next) => setState(() {
                  _clearDraftResult();
                  _headers = next;
                }),
              ),
            if (_type == McpServerType.inMemory) const SizedBox(height: 16),
            if (!_isHttp)
              _kvEditor(
                context,
                label: '环境变量',
                pairs: _env,
                keyHint: '如 API_KEY',
                valueHint: '如 your-api-key',
                addLabel: '添加环境变量',
                onChanged: (next) => setState(() => _env = next),
              ),
          ],
        ),
      ),
    );
  }

  Widget _kvEditor(
    BuildContext context, {
    required String label,
    required List<_KvPair> pairs,
    required String keyHint,
    required String valueHint,
    required String addLabel,
    required ValueChanged<List<_KvPair>> onChanged,
  }) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: theme.textTheme.titleSmall?.copyWith(
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        for (final pair in pairs)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: pair.key,
                    onChanged: _onDraftChanged,
                    decoration: InputDecoration(
                      hintText: keyHint,
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: pair.value,
                    onChanged: _onDraftChanged,
                    obscureText: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: InputDecoration(
                      hintText: valueHint,
                      isDense: true,
                    ),
                  ),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    LucideIcons.trash2,
                    size: 18,
                    color: theme.colorScheme.error,
                  ),
                  onPressed: () {
                    pair.dispose();
                    onChanged(pairs.where((p) => p != pair).toList());
                  },
                ),
              ],
            ),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: () => onChanged([...pairs, _KvPair()]),
            icon: const Icon(LucideIcons.plus, size: 16),
            label: Text(addLabel),
          ),
        ),
      ],
    );
  }

  Widget _toolsCard(BuildContext context, McpServer server) {
    final external = server.type != McpServerType.inMemory;
    final status = external ? ref.watch(mcpStatusProvider(server)) : null;
    final cached = external
        ? ref.read(mcpConnectionManagerProvider).cachedTools(server)
        : null;
    return ModelSettingsCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: _sectionTitle(context, LucideIcons.blocks, '可用工具'),
              ),
              if (_isHttp)
                OutlinedButton.icon(
                  onPressed: _testing
                      ? () => setState(_clearDraftResult)
                      : _testConnection,
                  icon: _testing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(LucideIcons.plug, size: 16),
                  label: Text(_testing ? '取消' : '测试连接'),
                ),
            ],
          ),
          const SizedBox(height: 12),
          if (!external)
            _builtinTools(context)
          else ...[
            if (cached != null && cached.isNotEmpty)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text('当前可用 ${cached.length} 个工具'),
                subtitle: status?.loaded == true ? const Text('当前对话已加载') : null,
                children: [
                  for (final tool in cached)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: _toolRow(
                        context,
                        tool.withName(tool.toolName).definition,
                      ),
                    ),
                ],
              )
            else if (cached != null)
              const Text('暂无可用工具')
            else if (!_isHttp)
              const Text('请从上方菜单测试连接'),
            if (_isHttp) ...[const SizedBox(height: 8), _remoteTools(context)],
          ],
        ],
      ),
    );
  }

  /// 可用工具 body for remote (sse / streamableHttp) servers: the live discovery
  /// result from the last 测试 — the discovered tools, an error, or a hint to run
  /// it.
  Widget _remoteTools(BuildContext context) {
    final theme = Theme.of(context);
    final error = _testError;
    if (error != null) {
      return Text(
        error,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.error,
        ),
      );
    }
    final tools = _discovered;
    if (tools == null) {
      return Text(
        '测试使用上方填写的配置，无需保存。',
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      );
    }
    if (tools.isEmpty) {
      return Text(
        '连接成功，但没有可用工具。',
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('测试结果 · ${tools.length} 个工具'),
        for (final tool in tools) ...[
          const SizedBox(height: 12),
          _toolRow(context, tool),
        ],
      ],
    );
  }

  /// 可用工具 body for built-in servers: the static catalog
  /// (`builtin_tool_catalog.dart`); calculator / time run in-process.
  Widget _builtinTools(BuildContext context) {
    final theme = Theme.of(context);
    final tools = builtinToolsFor(_server?.name ?? '');
    final runnable = kLocallyRunnableBuiltins.contains(_server?.name);
    if (tools.isEmpty) {
      return Text(
        '该服务器暂无可用工具。',
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < tools.length; i++) ...[
          if (i > 0) const SizedBox(height: 12),
          _toolRow(context, tools[i]),
        ],
        const SizedBox(height: 12),
        Text(
          runnable ? '已接入对话，工具调用即时生效。' : '工具调用需接入设备插件后生效（即将支持）。',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  Widget _toolRow(BuildContext context, McpToolDefinition tool) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              LucideIcons.wrench,
              size: 14,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                tool.name,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  fontFamily: 'monospace',
                ),
              ),
            ),
          ],
        ),
        if (tool.description.isNotEmpty) ...[
          const SizedBox(height: 2),
          Padding(
            padding: const EdgeInsets.only(left: 20),
            child: Text(
              tool.description,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _dangerCard(BuildContext context) {
    final theme = Theme.of(context);
    return ModelSettingsCard(
      padding: const EdgeInsets.all(16),
      child: SizedBox(
        width: double.infinity,
        child: OutlinedButton.icon(
          onPressed: _delete,
          style: OutlinedButton.styleFrom(
            foregroundColor: theme.colorScheme.error,
            side: BorderSide(
              color: theme.colorScheme.error.withValues(alpha: 0.5),
            ),
          ),
          icon: const Icon(LucideIcons.trash2, size: 18),
          label: const Text('删除服务器'),
        ),
      ),
    );
  }

  Widget _sectionTitle(BuildContext context, IconData icon, String title) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Icon(icon, size: 18, color: theme.colorScheme.primary),
        const SizedBox(width: 8),
        Text(
          title,
          style: theme.textTheme.titleMedium?.copyWith(
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

/// A live, editable header / env pair backing the 高级设置 key-value editors.
class _KvPair {
  _KvPair({String key = '', String value = ''})
    : key = TextEditingController(text: key),
      value = TextEditingController(text: value);

  final TextEditingController key;
  final TextEditingController value;

  void dispose() {
    key.dispose();
    value.dispose();
  }
}
