import 'package:aetherlink_flutter/features/chat/domain/entities/message.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_role.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_status.dart';
import 'package:aetherlink_flutter/features/chat/domain/message_ordering.dart';
import 'package:aetherlink_flutter/features/chat/domain/message_tree_builder.dart';
import 'package:aetherlink_flutter/shared/domain/topic.dart';

enum MessageTreeIntegrityStatus { valid, repaired, unresolved }

class MessageTreeIntegrityResult {
  const MessageTreeIntegrityResult({
    required this.status,
    required this.topic,
    required this.root,
    required this.messages,
    this.reason,
  });

  final MessageTreeIntegrityStatus status;
  final Topic? topic;
  final Message? root;
  final List<Message> messages;
  final String? reason;

  bool get isUnresolved => status == MessageTreeIntegrityStatus.unresolved;
}

MessageTreeIntegrityResult analyzeTopicMessageTree({
  required Topic? topic,
  required List<Message> messages,
  required String Function() createRootId,
}) {
  final roots = messages.where((m) => m.role == MessageRole.root).toList();
  final content = messages.where((m) => m.role != MessageRole.root).toList();
  final root = roots.length == 1 ? roots.single : null;

  MessageTreeIntegrityResult unresolved(String reason) =>
      MessageTreeIntegrityResult(
        status: MessageTreeIntegrityStatus.unresolved,
        topic: topic,
        root: root,
        messages: content,
        reason: reason,
      );

  if (topic == null) return unresolved('话题不存在');
  if (roots.length > 1) return unresolved('存在多个虚拟根');
  if (root?.parentId != null) return unresolved('虚拟根存在父节点');
  if (messages.any((m) => m.topicId != topic.id) ||
      messages.map((m) => m.id).toSet().length != messages.length) {
    return unresolved('话题归属或消息 ID 冲突');
  }

  MessageTreeIntegrityResult resolved(
    List<Message> candidate,
    Message? candidateRoot,
    String? fallbackActive,
  ) {
    if (candidate.isNotEmpty &&
        (candidateRoot == null || !_isRooted(candidate, candidateRoot.id))) {
      return unresolved('候选树存在缺父、环或不可达节点');
    }
    final ids = candidate.map((m) => m.id).toSet();
    final active = ids.contains(topic.activeNodeId)
        ? topic.activeNodeId
        : fallbackActive;
    final changed =
        candidateRoot != root ||
        active != topic.activeNodeId ||
        _hasPlacementChanges(content, candidate);
    return MessageTreeIntegrityResult(
      status: changed
          ? MessageTreeIntegrityStatus.repaired
          : MessageTreeIntegrityStatus.valid,
      topic: topic.copyWith(activeNodeId: active),
      root: candidateRoot,
      messages: candidate,
    );
  }

  if (content.isEmpty) return resolved(content, root, null);
  final legacy = content.where((m) => m.parentId == null).toList()
    ..sort(compareMessagesChronologically);
  final linked = content.where((m) => m.parentId != null).toList();

  if (legacy.isEmpty) {
    if (root == null || !_isRooted(content, root.id)) {
      return unresolved('消息树存在缺父、环或不可达节点');
    }
    return resolved(content, root, _selectedLeaf(content, root.id));
  }

  if (linked.isNotEmpty) {
    if (root == null || !_isRooted(linked, root.id)) {
      return unresolved('新子树不完整或依赖游离历史');
    }
    final earliest = linked
        .map((m) => m.createdAt)
        .reduce((a, b) => a.isBefore(b) ? a : b);
    if (!legacy.last.createdAt.isBefore(earliest)) {
      return unresolved('旧历史与新子树时间重叠');
    }
    if (_hasCrossGroupReferences(legacy, linked)) {
      return unresolved('旧历史与新子树存在跨集合分组');
    }
  }

  final candidateRoot =
      root ??
      Message(
        id: createRootId(),
        role: MessageRole.root,
        assistantId: topic.assistantId,
        topicId: topic.id,
        createdAt: topic.createdAt,
        status: MessageStatus.success,
      );
  final placements = buildMessageTree(legacy);
  var maxGroup = 0;
  for (final m in content) {
    if (m.siblingsGroupId > maxGroup) maxGroup = m.siblingsGroupId;
  }
  final rebuilt = [
    for (final m in legacy)
      m.copyWith(
        parentId: placements[m.id]!.parentId ?? candidateRoot.id,
        siblingsGroupId: placements[m.id]!.siblingsGroupId == 0
            ? 0
            : placements[m.id]!.siblingsGroupId + maxGroup,
      ),
  ];
  final legacyLeaf = findActiveNodeId(rebuilt)!;
  final candidate = [
    ...rebuilt,
    for (final m in linked)
      if (m.parentId == candidateRoot.id)
        m.copyWith(parentId: legacyLeaf)
      else
        m,
  ];
  // 先验证再选择叶子，避免损坏候选的环导致下潜不终止。
  if (!_isRooted(candidate, candidateRoot.id)) {
    return unresolved('旧历史无法安全建树');
  }
  return resolved(
    candidate,
    candidateRoot,
    linked.isEmpty ? legacyLeaf : _selectedLeaf(candidate, candidateRoot.id),
  );
}

bool _hasPlacementChanges(List<Message> before, List<Message> after) {
  final byId = {for (final m in before) m.id: m};
  return after.any(
    (m) =>
        byId[m.id]?.parentId != m.parentId ||
        byId[m.id]?.siblingsGroupId != m.siblingsGroupId,
  );
}

bool _isRooted(List<Message> content, String rootId) {
  final ids = content.map((m) => m.id).toSet();
  if (ids.contains(rootId)) return false;
  final children = <String, List<String>>{};
  for (final m in content) {
    final parent = m.parentId;
    if (parent == null || (parent != rootId && !ids.contains(parent))) {
      return false;
    }
    (children[parent] ??= []).add(m.id);
  }
  final stack = <String>[rootId];
  var reached = 0;
  while (stack.isNotEmpty) {
    final next = children[stack.removeLast()] ?? const <String>[];
    reached += next.length;
    stack.addAll(next);
  }
  return reached == content.length;
}

String? _selectedLeaf(List<Message> content, String rootId) {
  final children = <String, List<Message>>{};
  for (final m in content) {
    (children[m.parentId!] ??= []).add(m);
  }
  var current = rootId;
  while (true) {
    final next = children[current];
    if (next == null || next.isEmpty) break;
    next.sort(compareMessagesChronologically);
    current = next
        .lastWhere((m) => m.foldSelected == true, orElse: () => next.last)
        .id;
  }
  return current == rootId ? null : current;
}

bool _hasCrossGroupReferences(List<Message> legacy, List<Message> linked) {
  final oldIds = legacy.map((m) => m.id).toSet();
  final newIds = linked.map((m) => m.id).toSet();
  final oldAsks = legacy
      .map((m) => m.askId)
      .whereType<String>()
      .where((id) => id.isNotEmpty)
      .toSet();
  final newAsks = linked
      .map((m) => m.askId)
      .whereType<String>()
      .where((id) => id.isNotEmpty)
      .toSet();
  final oldGroups = legacy
      .map((m) => m.siblingsGroupId)
      .where((id) => id > 0)
      .toSet();
  return oldAsks.intersection(newIds).isNotEmpty ||
      newAsks.intersection(oldIds).isNotEmpty ||
      oldAsks.intersection(newAsks).isNotEmpty ||
      linked.any((m) => oldGroups.contains(m.siblingsGroupId));
}
