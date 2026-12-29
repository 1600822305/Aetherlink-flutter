/// 建连失败后的冷却时间：期间不再重试，直接报上次的错。
const Duration kMcpReconnectCooldown = Duration(seconds: 30);

/// 一轮对话里等待外部服务器给出工具列表的时限：超时的服务器本轮跳过，
/// 建连在后台继续，下一轮即可用。
const Duration kMcpDiscoveryDeadline = Duration(milliseconds: 350);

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
  bool get canStart =>
      status == McpServerStatus.stopped || status == McpServerStatus.error;
  final String? error;
  final List<String> logs;
}
