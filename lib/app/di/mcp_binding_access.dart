import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:aetherlink_flutter/app/di/agent_data_access.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_profile_providers.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_profile.dart';

class McpBindingConflict implements Exception {
  const McpBindingConflict();
  @override
  String toString() => '档案或接入范围已变化，请重新确认';
}

typedef McpBindingChange = ({String serverId, String profileId, bool attach});

class McpBindings {
  const McpBindings(this.ref);
  final Ref ref;

  Future<AgentProfile?> profile(String id) =>
      ref.read(agentDaoProvider).getProfile(id);

  bool isAttached(String profileId, String serverId) => ref
      .read(agentProfilesProvider)
      .any((p) => p.id == profileId && p.mcpServerIds.contains(serverId));

  Future<Set<String>> references(String serverId) async => {
    for (final p in await ref.read(agentDaoProvider).getAllProfiles())
      if (p.mcpServerIds.contains(serverId)) p.id,
  };

  // 档案和设置 KV 共用同一个 Drift 句柄，直到提交成功才通知观察者。
  Future<T> commit<T>({
    required Future<T> Function() writeSettings,
    McpBindingChange? binding,
    String? removeId,
    Set<String>? expectedReferences,
    bool Function()? isCanceled,
  }) async {
    final dao = ref.read(agentDaoProvider);
    final changes = <String, Set<String>>{};
    final result = await dao.transaction(() async {
      final profiles = binding == null
          ? await dao.getAllProfiles()
          : [if (await dao.getProfile(binding.profileId) case final p?) p];
      if (binding != null && !profiles.any((p) => p.id == binding.profileId)) {
        throw const McpBindingConflict();
      }
      if (removeId != null && expectedReferences != null) {
        final actual = {
          for (final p in profiles)
            if (p.mcpServerIds.contains(removeId)) p.id,
        };
        if (actual.length != expectedReferences.length ||
            !actual.containsAll(expectedReferences)) {
          throw const McpBindingConflict();
        }
      }
      final value = await writeSettings();
      for (final p in profiles) {
        final ids = {...p.mcpServerIds};
        final changed = removeId != null
            ? ids.remove(removeId)
            : binding != null &&
                  binding.profileId == p.id &&
                  (binding.attach
                      ? ids.add(binding.serverId)
                      : ids.remove(binding.serverId));
        if (!changed) continue;
        await dao.upsertProfile(p.copyWith(mcpServerIds: ids));
        changes[p.id] = ids;
      }
      if (isCanceled?.call() == true) throw const McpWriteCancelled();
      return value;
    });
    if (changes.isNotEmpty && ref.exists(agentProfilesProvider)) {
      ref.read(agentProfilesProvider.notifier).publishMcpBindings(changes);
    }
    return result;
  }
}

class McpWriteCancelled implements Exception {
  const McpWriteCancelled();
}

class McpTaskContext {
  McpTaskContext(this.profileId);
  final String profileId;
  Set<String> loadedServerIds = const {};
}
