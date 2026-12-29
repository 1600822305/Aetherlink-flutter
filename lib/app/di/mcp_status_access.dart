import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/app/di/dynamic_tool_catalog.dart';
import 'package:aetherlink_flutter/app/di/mcp_connection_access.dart';
import 'package:aetherlink_flutter/app/di/mcp_servers_access.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_providers.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_task.dart';
import 'package:aetherlink_flutter/shared/domain/mcp_server.dart';
import 'package:aetherlink_flutter/shared/mcp_client/connection/mcp_server_runtime.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/mcp_manage_diagnostics.dart';

final _activatedProvider = Provider.autoDispose<Set<String>?>((ref) {
  final taskId = ref.watch(selectedAgentTaskIdProvider);
  if (taskId == null) return null;
  final task = ref.watch(
    agentTaskProvider(
      taskId,
    ).select((t) => t == null ? null : (profile: t.profileId, mode: t.mode)),
  );
  if (task == null ||
      task.profile != ref.watch(selectedAgentProfileIdProvider)) {
    return null;
  }
  if (task.mode == AgentSessionMode.ask || task.mode == AgentSessionMode.plan) {
    return const {};
  }
  final events = ref.watch(agentTaskEventsProvider(taskId)).value;
  final servers = ref.watch(mcpServersProvider).asData?.value;
  if (events == null || servers == null) return null;
  return activatedMcpServerKeysFromEvents(events, servers);
});

final _runtimeProvider = StreamProvider.autoDispose
    .family<(McpServerStatus, String?, String?, int), String>((ref, id) {
      final pool = ref.watch(mcpConnectionManagerProvider);
      return pool.changes.where((changed) => id == changed).map((_) {
        final state = pool.stateOf(id, includeLogs: false);
        return (
          state.status,
          state.error,
          pool.discoveryError(id),
          pool.catalogVersion(id),
        );
      }).distinct();
    });

final mcpRuntimeProvider = Provider.autoDispose
    .family<McpServerSnapshot, McpServer>((ref, server) {
      ref.watch(_runtimeProvider(server.id));
      return McpServerSnapshot(
        ref.watch(mcpConnectionManagerProvider),
        server,
        attached: null,
        activated: null,
      );
    });

final mcpStatusProvider = Provider.autoDispose
    .family<McpServerSnapshot, McpServer>((ref, server) {
      ref.watch(_runtimeProvider(server.id));
      final profileId = ref.watch(selectedAgentProfileIdProvider);
      final attached = ref.watch(
        agentProfilesProvider.select(
          (profiles) => profiles
              .where((p) => p.id == profileId)
              .firstOrNull
              ?.mcpServerIds
              .contains(server.id),
        ),
      );
      final activated = ref.watch(
        _activatedProvider.select(
          (ids) => ids?.contains(mcpDeferredKey(server.id)),
        ),
      );
      return McpServerSnapshot(
        ref.watch(mcpConnectionManagerProvider),
        server,
        attached: attached,
        activated: activated,
      );
    });
