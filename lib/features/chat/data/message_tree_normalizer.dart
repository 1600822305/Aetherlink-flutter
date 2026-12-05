import 'package:aetherlink_flutter/core/database/app_database.dart';
import 'package:aetherlink_flutter/core/utils/id_generator.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message.dart';
import 'package:aetherlink_flutter/features/chat/domain/message_tree_integrity.dart';

Future<MessageTreeIntegrityResult> normalizeTopicMessageTree(
  AppDatabase db,
  String topicId,
) => db.transaction(() async {
  final topic = await db.topicDao.getById(topicId);
  final rows = await (db.select(
    db.messageRows,
  )..where((t) => t.topicId.equals(topicId))).get();
  final original = <String, Message>{for (final row in rows) row.id: row.data};
  final result = analyzeTopicMessageTree(
    topic: topic,
    messages: original.values.toList(),
    createRootId: () => generateId('root'),
  );
  if (result.status != MessageTreeIntegrityStatus.repaired) return result;
  final root = result.root;
  if (root != null && !original.containsKey(root.id)) {
    await db.messageDao.upsert(root);
  }
  for (final message in result.messages) {
    final before = original[message.id]!;
    if (before.parentId != message.parentId ||
        before.siblingsGroupId != message.siblingsGroupId) {
      await db.messageDao.upsert(message);
    }
  }
  if (result.topic != null &&
      topic?.activeNodeId != result.topic!.activeNodeId) {
    await db.topicDao.upsert(result.topic!);
  }
  return result;
});
