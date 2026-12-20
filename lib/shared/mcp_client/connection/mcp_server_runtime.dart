/// 每个服务器保留的日志行数上限（环形缓冲）。
const int kMcpLogMaxLines = 200;

/// 一个外部服务器连接的运行状态（设置页状态点）。
enum McpServerStatus { stopped, starting, running, error }

/// 外部服务器的可观测运行信息：状态 + 最近日志。
class McpServerRuntimeState {
  const McpServerRuntimeState({
    required this.status,
    this.error,
    this.logs = const [],
  });

  final McpServerStatus status;
  final String? error;
  final List<String> logs;
}
