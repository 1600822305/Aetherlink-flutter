import 'package:drift/drift.dart';

import 'package:aetherlink_flutter/core/database/app_database.dart';
import 'package:aetherlink_flutter/features/chat/data/datasources/local/message_blocks_table.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_block.dart';

part 'message_block_dao.g.dart';

/// Data-access object for the [MessageBlockRows] table. Reads/writes whole
/// [MessageBlock] entities (any of the 15 union variants) as a JSON blob,
/// keyed by id and indexed by message.
@DriftAccessor(tables: [MessageBlockRows])
class MessageBlockDao extends DatabaseAccessor<AppDatabase>
    with _$MessageBlockDaoMixin {
  MessageBlockDao(super.db);

  Future<List<MessageBlock>> getAll() async {
    final rows = await select(messageBlockRows).get();
    return rows.map((row) => row.data).toList();
  }

  /// (messageId, content) of every `main_text` block, filtered and projected
  /// in SQL so the image/file 块（含内联 base64）从不加载、也不做 JSON 反序列化 —
  /// 聊天搜索的全库扫描只需要这两个字段。
  Future<List<({String messageId, String content})>> getAllMainTexts() async {
    final rows = await customSelect(
      "SELECT message_id, json_extract(data, '\$.content') AS content "
      "FROM message_block_rows "
      "WHERE json_extract(data, '\$.type') = 'main_text'",
      readsFrom: {messageBlockRows},
    ).get();
    return [
      for (final row in rows)
        (
          messageId: row.read<String>('message_id'),
          content: row.readNullable<String>('content') ?? '',
        ),
    ];
  }

  Future<MessageBlock?> getById(String id) async {
    final row = await (select(
      messageBlockRows,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    return row?.data;
  }

  /// Blocks for the given ids, preserving the requested order and skipping ids
  /// with no stored block (mirrors the original `getMessageBlocksByIds`).
  Future<List<MessageBlock>> getByIds(List<String> ids) async {
    if (ids.isEmpty) return const [];
    final rows = await (select(
      messageBlockRows,
    )..where((t) => t.id.isIn(ids))).get();
    final byId = {for (final row in rows) row.id: row.data};
    return [
      for (final id in ids)
        if (byId.containsKey(id)) byId[id]!,
    ];
  }

  Future<List<MessageBlock>> getByMessageId(String messageId) async {
    final rows = await (select(
      messageBlockRows,
    )..where((t) => t.messageId.equals(messageId))).get();
    return rows.map((row) => row.data).toList();
  }

  /// Blocks of every message in [messageIds], grouped by message. Queried in
  /// batches because SQLite caps the number of bound variables per statement.
  Future<Map<String, List<MessageBlock>>> getByMessageIds(
    List<String> messageIds,
  ) async {
    const batchSize = 500;
    final byMessage = <String, List<MessageBlock>>{};
    for (var i = 0; i < messageIds.length; i += batchSize) {
      final batch = messageIds.skip(i).take(batchSize);
      final rows = await (select(
        messageBlockRows,
      )..where((t) => t.messageId.isIn(batch))).get();
      for (final row in rows) {
        (byMessage[row.messageId] ??= []).add(row.data);
      }
    }
    return byMessage;
  }

  /// The ids of every persisted block of [messageId] — the cheap projection
  /// used to prune blocks that are no longer referenced, without loading their
  /// (potentially large) payloads.
  Future<List<String>> getIdsByMessageId(String messageId) async {
    final query = selectOnly(messageBlockRows)
      ..addColumns([messageBlockRows.id])
      ..where(messageBlockRows.messageId.equals(messageId));
    final rows = await query.get();
    return [for (final row in rows) row.read(messageBlockRows.id)!];
  }

  Future<void> upsert(MessageBlock block) {
    return into(messageBlockRows).insertOnConflictUpdate(_companion(block));
  }

  Future<void> upsertAll(List<MessageBlock> blocks) async {
    await batch((b) {
      b.insertAllOnConflictUpdate(
        messageBlockRows,
        blocks.map(_companion).toList(),
      );
    });
  }

  Future<void> deleteById(String id) =>
      (delete(messageBlockRows)..where((t) => t.id.equals(id))).go();

  Future<void> deleteByIds(List<String> ids) async {
    if (ids.isEmpty) return;
    await (delete(messageBlockRows)..where((t) => t.id.isIn(ids))).go();
  }

  Future<void> deleteByMessageId(String messageId) => (delete(
    messageBlockRows,
  )..where((t) => t.messageId.equals(messageId))).go();

  MessageBlockRowsCompanion _companion(MessageBlock block) =>
      MessageBlockRowsCompanion.insert(
        id: block.id,
        messageId: block.messageId,
        data: block,
      );
}
