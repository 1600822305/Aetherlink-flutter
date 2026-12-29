import 'dart:convert';

import 'package:aetherlink_flutter/features/agent/domain/agent_event.dart';
import 'package:aetherlink_flutter/shared/mcp_client/mcp_redaction.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/mcp_manage_request.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/mcp_manage_tool.dart'
    show kMcpManageToolName;
import 'package:aetherlink_flutter/shared/mcp_tools/settings/skill_manage_tool.dart'
    show kSkillManageToolName;

typedef _Json = Map<String, dynamic>;
typedef ManagementItem = ({String name, String detail});

enum ManagementTool {
  mcp('MCP 管理'),
  skill('技能管理');

  const ManagementTool(this.label);
  final String label;

  static ManagementTool? of(String name) => switch (name) {
    kMcpManageToolName => mcp,
    kSkillManageToolName => skill,
    _ => null,
  };
}

/// 仅使用调用当时的快照。历史卡片不能用现在的连接或技能状态补齐缺失字段。
class ManagementToolView {
  const ManagementToolView({
    required this.tool,
    required this.action,
    required this.state,
    this.target,
    this.outcome,
    this.facts = const [],
    this.description,
    this.warning,
    this.items = const [],
  });

  final ManagementTool tool;
  final String action;
  final AgentToolCallState state;
  final String? target;
  final String? outcome;
  final List<String> facts;
  final String? description;
  final String? warning;
  final List<ManagementItem> items;

  String get title => [tool.label, if (action.isNotEmpty) action].join(' · ');
  String get compactTitle => action.isEmpty ? tool.label : action;
  String get preview {
    if (warning case final problem?) {
      return state == AgentToolCallState.failure ? '失败 · $problem' : problem;
    }
    if (state != AgentToolCallState.success) {
      return [status, ?description].join(' · ');
    }
    if (items.isNotEmpty) {
      final names = items.take(2).map((item) => item.name).join('、');
      return [?outcome, items.length > 2 ? '$names 等' : names].join(' · ');
    }
    return outcome ??
        (facts.isNotEmpty ? facts.take(3).join(' · ') : description ?? status);
  }

  String get headline => [title, ?target].join(' · ');
  String get approvalSummary => [
    [compactTitle, ?target].join(' · '),
    if (tool == ManagementTool.skill) '作用范围为全局技能库',
    ?description,
  ].join('\n');
  String get status => switch (state) {
    AgentToolCallState.running => '执行中',
    AgentToolCallState.waitingApproval => '等待授权',
    AgentToolCallState.denied => '已拒绝',
    AgentToolCallState.failure => '失败',
    AgentToolCallState.success => warning == null ? '成功' : '需注意',
  };
  String get summary => [
    '$headline · $status',
    if (facts.isNotEmpty) facts.join(' · '),
    ?description,
    ?warning,
    for (final item in items)
      [item.name, if (item.detail.isNotEmpty) item.detail].join(' · '),
  ].join('\n');
}

final _views = Expando<ManagementToolView>();

ManagementToolView? managementToolView(ToolCallEvent event) {
  final tool = ManagementTool.of(event.toolName);
  if (tool == null) return null;
  return _views[event] ??= _buildView(event, tool);
}

_Json _decode(String? raw) {
  if (raw == null || !raw.trimLeft().startsWith('{')) return const {};
  try {
    final value = jsonDecode(raw);
    if (value is _Json) return value;
  } on FormatException {
    // 流式参数、输出截断或旧版本纯文本都可能不是完整 JSON。
  }
  return const {};
}

String? _text(Object? value) {
  if (value is! String || value.trim().isEmpty) return null;
  return redactMcpText(value).replaceAll(RegExp(r'\s+'), ' ').trim();
}

String? _enabled(_Json data) => switch (data['enabled'] ?? data['isActive']) {
  true => '已启用',
  false => '已停用',
  _ => null,
};

String? _attached(_Json data) => switch (data['attached']) {
  true => '已接入',
  false => '未接入',
  _ => null,
};

String? _runtime(_Json data) => switch (data['runtime']) {
  'running' => '已运行',
  'starting' => '启动中',
  'stopped' => '未运行',
  'error' => '运行异常',
  _ => null,
};

String? _transport(_Json data) => switch (data['type']) {
  'streamableHttp' => 'HTTP',
  'sse' || 'httpStream' => 'SSE',
  'stdio' => 'stdio',
  _ => null,
};

String? _source(_Json data) => switch (data['source']) {
  'builtin' => '内置',
  'user' => '自定义',
  'community' => '社区',
  _ => null,
};

String? _version(_Json data) {
  final version = _text(data['version']);
  if (version == null || version.startsWith('v')) return version;
  return 'v$version';
}

String? _stage(_Json error) => switch (error['stage']) {
  'parse' => '参数解析',
  'validate' => '配置校验',
  'persist' => '保存配置',
  'reconcile' => '同步连接',
  'connect' => '建立连接',
  'handshake' => '协议握手',
  'discovery' => '工具发现',
  _ => null,
};

String _action(ManagementTool tool, String? action, _Json args) =>
    switch (action) {
      'list' => tool == ManagementTool.mcp ? '服务器列表' : '技能列表',
      'add' => tool == ManagementTool.mcp ? '添加服务器' : '新建技能',
      'update' => tool == ManagementTool.mcp ? '更新配置' : '修改技能',
      'remove' => tool == ManagementTool.mcp ? '删除服务器' : '删除技能',
      'toggle' => switch (args['enabled']) {
        true => tool == ManagementTool.mcp ? '启用 MCP' : '启用技能',
        false => tool == ManagementTool.mcp ? '停用 MCP' : '停用技能',
        _ => '切换启用状态',
      },
      McpManageActions.get => '查看配置',
      McpManageActions.status => '查询状态',
      McpManageActions.workspaces => '运行环境',
      McpManageActions.validate => '校验配置',
      McpManageActions.attach => '接入当前档案',
      McpManageActions.detach => '移出当前档案',
      McpManageActions.tools => args['refresh'] == true ? '刷新工具' : '工具清单',
      McpManageActions.test => args['config'] is Map ? '测试草稿' : '测试连接',
      McpManageActions.logs => '查看日志',
      McpManageActions.restart => '重启连接',
      _ => '',
    };

ManagementToolView _buildView(ToolCallEvent event, ManagementTool tool) {
  final args = _decode(event.argsDetail);
  final op = _text(args['action'])?.toLowerCase();
  final action = _action(tool, op, args);
  final target = _text(args['name']) ?? _text(args['id']);
  final state = event.state;
  final isSkill = tool == ManagementTool.skill;
  final newName = isSkill && op == 'update' ? _text(args['new_name']) : null;
  if (state == AgentToolCallState.running ||
      state == AgentToolCallState.waitingApproval ||
      state == AgentToolCallState.denied) {
    return ManagementToolView(
      tool: tool,
      action: action,
      state: state,
      target: newName != null && target != null && newName != target
          ? '$target → $newName'
          : target,
      description: state == AgentToolCallState.denied
          ? (event.resultSummary == '策略禁止' ? '权限策略禁止此操作' : '未执行此操作')
          : state == AgentToolCallState.running && op == null
          ? '正在准备参数…'
          : isSkill
          ? _skillChanges(args)
          : null,
    );
  }
  final result = _decode(event.resultDetail);
  final payload = result['data'];
  final data = payload is _Json ? payload : const <String, dynamic>{};
  final failed =
      state == AgentToolCallState.failure || result['success'] == false;
  if (failed) {
    final info = result['errorInfo'];
    final message = _text(result['error']);
    return ManagementToolView(
      tool: tool,
      action: action,
      state: AgentToolCallState.failure,
      target: _text(data['name']) ?? target,
      facts: [
        if (data['configured'] == true) '配置已保存',
        if (data['isolated'] == true) '临时验证',
        if (info is _Json) ...[?_stage(info), ?_text(info['code'])],
      ],
      warning:
          (info is _Json ? _text(info['message']) : null) ??
          (message != null && !message.startsWith('skill_manage 执行失败')
              ? message
              : switch (event.resultSummary) {
                  '已中断 ✗' => '操作已中断',
                  '超时 ✗' => '执行超时，请核对实际状态',
                  _ => '操作未完成，请查看调用详情',
                }),
      description: _nextStep(data),
    );
  }
  if ((op == 'list' || op == null) && payload is List) {
    final rows = payload.whereType<_Json>().toList();
    final states = rows.map((row) => row['enabled'] ?? row['isActive']);
    final issues = rows
        .where((row) => row['error'] is _Json || row['runtime'] == 'error')
        .length;
    return ManagementToolView(
      tool: tool,
      action: _action(tool, 'list', args),
      state: state,
      target: payload.isEmpty
          ? (isSkill ? '暂无技能' : '尚未配置外部服务器')
          : [
              '共 ${payload.length} 个',
              if (rows.length == payload.length &&
                  states.every((value) => value is bool))
                '已启用 ${states.where((value) => value == true).length} 个',
            ].join(' · '),
      warning: issues > 0 ? '$issues 个服务器状态异常' : null,
      items: [
        for (final row in rows)
          (
            name: _text(row['name']) ?? _text(row['id']) ?? '未命名',
            detail: [
              if (isSkill) ?_source(row) else ?_transport(row),
              if (isSkill) ?_version(row),
              ?_enabled(row),
              if (!isSkill) ?_runtime(row),
              if (row['attached'] == true) '已接入',
            ].join(' · '),
          ),
      ],
    );
  }
  if (data.isEmpty) {
    return ManagementToolView(
      tool: tool,
      action: action,
      state: state,
      target: target,
      description: event.resultOverflowPath != null
          ? '结果较长，可在详情中查看全文'
          : '点按查看调用详情',
    );
  }
  final nested =
      data[switch (op) {
        'add' => 'added',
        'update' => 'updated',
        'remove' => 'removed',
        _ => '',
      }];
  final record = nested is _Json ? {...nested, ...data} : data;
  final name = _text(record['name']) ?? _text(data['removed']) ?? target;
  if (isSkill) {
    final tags = record['tags'];
    final changes = op == 'update' ? _skillChanges(args) : null;
    return ManagementToolView(
      tool: tool,
      action: action,
      state: state,
      target: newName != null && _text(args['name']) != null && target != name
          ? '$target → $name'
          : name,
      outcome: switch (op) {
        'update' when changes != null => [
          changes,
          ?_enabled(record),
        ].join(' · '),
        'toggle' => ['全局技能库', ?_enabled(record)].join(' · '),
        'remove' => '已从全局技能库删除',
        _ => null,
      },
      facts: [
        ?_source(record),
        ?_enabled(record),
        ?_version(record),
        if (tags is List)
          for (final tag in tags.take(3)) ?_text(tag),
      ],
      description: changes ?? _text(record['description']),
    );
  }
  return _mcpView(op, action, name, record);
}

String? _skillChanges(_Json args) {
  final fields = [
    if (args.containsKey('new_name')) '名称',
    if (args.containsKey('description')) '描述',
    if (args.containsKey('content')) '正文',
    if (args.containsKey('tags')) '标签',
  ];
  return fields.isEmpty ? null : '涉及${fields.join('、')}';
}

String? _nextStep(_Json data) => switch (data['nextAction']) {
  'attach' => '可接入当前档案',
  'load_mcp_tools' => '可装载到当前任务',
  'test' => '可测试连接并发现工具',
  'update' => '请核对配置和凭据',
  'logs' => '可查看脱敏日志排查',
  'workspaces' => '请检查运行环境与依赖',
  'status' => '请先核对当前状态',
  'validate' => '请重新校验配置',
  _ => null,
};

ManagementToolView _mcpView(
  String? op,
  String action,
  String? name,
  _Json data,
) {
  final items = <ManagementItem>[];
  String? warning;
  String? description;
  String? outcome;
  final isRemoved = op == McpManageActions.remove;
  final isolated = data['isolated'] == true;
  final count = data['toolCount'];
  final total = data['totalCount'];
  final error = data['error'];
  final facts = <String>[
    ?_transport(data),
    ?_text(data['runEnvironment']),
    if (isolated) '临时验证',
    if (data['configured'] == false && !isRemoved) '未保存',
    if (data['configured'] == true) '已配置',
    if (!isRemoved) ...[
      ?_enabled(data),
      if (!isolated) ?_runtime(data),
      ?_attached(data),
      if (data['handshake'] == 'reused') '复用连接',
      if (data['handshake'] == 'completed') '握手成功',
      if (count is int)
        if (total is int && total > count)
          '$count / $total 个可用'
        else
          '可用工具 $count 个'
      else if (data['discovered'] == false)
        '发现失败'
      else if (data['cached'] == false)
        '暂无缓存'
      else if (data.containsKey('toolCount'))
        '待发现',
      if (!isolated && data['loaded'] is bool)
        data['loaded'] == true ? '已装载' : '未装载',
    ],
  ];
  switch (op) {
    case McpManageActions.status:
      outcome = [
        if ((data['enabled'] ?? data['isActive']) == false)
          '已停用'
        else
          ?_runtime(data),
        ?_attached(data),
        if (data['loaded'] == true) '已装载' else if (count is int) '$count 个工具',
      ].join(' · ');
    case McpManageActions.add:
    case McpManageActions.update:
    case McpManageActions.toggle:
    case McpManageActions.attach:
      outcome = [
        ?_transport(data),
        ?_enabled(data),
        ?_attached(data),
      ].join(' · ');
    case McpManageActions.detach:
      outcome = '其他档案不受影响';
    case McpManageActions.test:
    case McpManageActions.restart:
      outcome = [
        if (isolated)
          '临时验证'
        else if (data['handshake'] == 'reused')
          '复用连接'
        else if (data['handshake'] == 'completed')
          '握手成功',
        if (count is int) '$count 个工具',
        if (data['elapsedMs'] case final int ms) '$ms ms',
      ].join(' · ');
    case McpManageActions.workspaces:
      final workspaces = data['workspaces'];
      if (workspaces is List) {
        for (final row in workspaces.whereType<_Json>()) {
          items.add((
            name: _text(row['name']) ?? _text(row['id']) ?? '未命名',
            detail: [
              ?_text(row['backend']),
              if (row['default'] == true) '默认',
            ].join(' · '),
          ));
        }
        name = items.isEmpty ? '暂无可执行工作区' : '${items.length} 个可执行工作区';
        description = _text(data['hint']);
      }
    case McpManageActions.validate:
      final duplicates = data['possibleDuplicateIds'];
      if (data['valid'] == true) facts.add('格式有效');
      if (data['nameConflict'] == true) {
        warning = '已有同名服务器，请核对现有配置';
      } else if (duplicates is List && duplicates.isNotEmpty) {
        warning = '发现 ${duplicates.length} 个相似配置，请核对后再添加';
      } else {
        description = '仅校验配置，尚未测试连接';
      }
    case McpManageActions.remove:
      final detached = data['detachedProfiles'];
      if (detached is int && detached > 0) description = '已从 $detached 个档案移出';
      outcome = description ?? '已删除全局配置';
    case McpManageActions.tools:
      outcome = count is int
          ? '$count 个可用'
          : data['cached'] == false
          ? '暂无缓存'
          : null;
      final names = data['tools'];
      final exposed = data['exposedNames'];
      if (names is List) {
        for (final (i, value) in names.indexed) {
          final raw = _text(value);
          if (raw == null) continue;
          final label = exposed is List && i < exposed.length
              ? _text(exposed[i])
              : null;
          items.add((
            name: raw,
            detail: label == null || label == raw ? '' : label,
          ));
        }
      }
      if (count == 0) {
        description = total is int && total > 0 ? '所有工具均已禁用' : '未发现可用工具';
        outcome = description;
      } else if (data['cached'] == false) {
        description = '可主动刷新工具清单';
      }
    case McpManageActions.logs:
      final logs = data['logs'];
      if (logs is String) {
        final lines = const LineSplitter().convert(logs).length;
        outcome = lines == 0 ? '暂无进程日志' : '最近 $lines 行脱敏日志';
        description = lines == 0
            ? '暂无进程日志'
            : '详情中有 $lines 行脱敏日志${data['truncated'] == true ? '（已截断）' : ''}';
      }
    case McpManageActions.get:
      final config = data['config'];
      if (config is _Json) {
        final uri = Uri.tryParse(_text(config['origin']) ?? '');
        if (uri != null &&
            uri.host.isNotEmpty &&
            (uri.scheme == 'http' || uri.scheme == 'https')) {
          description = uri.origin;
          outcome = [?_transport(data), description].join(' · ');
        }
        if (config['timeout'] case final int seconds) {
          facts.add('超时 $seconds 秒');
        }
        if (config['disabledTools'] case final List<Object?> disabled
            when disabled.isNotEmpty) {
          facts.add('禁用 ${disabled.length} 个工具');
        }
      }
  }
  if (error is _Json) {
    warning = _text(error['message']) ?? '服务器状态异常';
    facts.addAll([?_stage(error), ?_text(error['code'])]);
  } else if (!isolated && !isRemoved && data['runtime'] == 'error') {
    warning = '服务器状态异常，请查看连接日志';
  }
  if (data['credentialsDropped'] == true) {
    warning = '目标已变更，旧凭据未沿用。请在设置中重新填写。';
  } else if (isolated) {
    description = data['configured'] == false ? '未保存草稿' : '正式连接状态不变';
  } else if (op != McpManageActions.detach && op != McpManageActions.logs) {
    description ??= _nextStep(data);
  }
  return ManagementToolView(
    tool: ManagementTool.mcp,
    action: action,
    state: AgentToolCallState.success,
    target: name,
    outcome: outcome == '' ? null : outcome,
    facts: facts,
    description: description,
    warning: warning,
    items: items,
  );
}
