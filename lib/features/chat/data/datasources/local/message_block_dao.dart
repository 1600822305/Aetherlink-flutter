import 'dart:convert';
import 'dart:math' as math;

import 'package:drift/drift.dart';

import 'package:aetherlink_flutter/core/database/app_database.dart';
import 'package:aetherlink_flutter/features/chat/data/datasources/local/message_blocks_table.dart';
import 'package:aetherlink_flutter/features/chat/data/datasources/local/model_converters.dart';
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

  /// 在 SQL 里完成聊天搜索的筛选、排序和截断，只把前 [limit] 条正文读出来；
  /// 全部放到 Dart 里做要把整个库搬到主线程，聊天记录一多就会卡住界面。
  ///
  /// [terms] 须已转小写。每条消息取第一个命中的 `main_text` 块，排序规则与
  /// `runChatSearch` 的打分一致：命中次数（封顶 10 次）多的在前，相同则新的在前。
  /// `total` 是截断前命中的消息数。
  Future<({List<({String messageId, String content})> texts, int total})>
  searchMainTexts(
    List<String> terms, {
    required bool matchAll,
    required int limit,
  }) async {
    if (terms.isEmpty) {
      return (
        texts: const <({String messageId, String content})>[],
        total: 0,
      );
    }
    const content = "json_extract(b.data, '\$.content')";
    final conditions = <String>[];
    final occurrences = <String>[];
    final variables = <Variable<Object>>[];
    for (final (i, term) in terms.indexed) {
      final p = '?${i + 1}';
      final glob = _caseInsensitiveGlob(term);
      variables.add(Variable<String>(glob ?? term));
      conditions.add(
        glob == null ? 'instr(lower($content), $p) > 0' : '$content GLOB $p',
      );
      // GLOB 数不出次数，按 1 次算；读出来以后 Dart 会重新精确打分。
      occurrences.add(
        glob == null
            ? '(length($content) - length(replace(lower($content), $p, \'\')))'
                  ' / length($p)'
            : '($content GLOB $p)',
      );
    }
    variables.add(Variable<int>(limit));

    final rows = await customSelect(
      '''
WITH matched AS (
  SELECT b.message_id, MIN(b.rowid) AS block_rowid, m.created_at,
         min(10, ${occurrences.join(' + ')}) AS score
  FROM message_block_rows b
  JOIN message_rows m ON m.id = b.message_id
  JOIN topic_rows t ON t.id = m.topic_id
  WHERE json_extract(b.data, '\$.type') = 'main_text'
    AND (${conditions.join(matchAll ? ' AND ' : ' OR ')})
  GROUP BY b.message_id
), top AS (
  SELECT *, COUNT(*) OVER () AS total FROM matched
  ORDER BY score DESC, created_at DESC
  LIMIT ?${terms.length + 1}
)
SELECT top.message_id, top.total, $content AS content
FROM top JOIN message_block_rows b ON b.rowid = top.block_rowid
ORDER BY top.score DESC, top.created_at DESC
''',
      variables: variables,
      readsFrom: {messageBlockRows},
    ).get();
    return (
      texts: [
        for (final row in rows)
          (
            messageId: row.read<String>('message_id'),
            content: row.read<String>('content'),
          ),
      ],
      total: rows.isEmpty ? 0 : rows.first.read<int>('total'),
    );
  }

  /// SQLite 的 `lower()` 只认 ASCII。[term] 含其他有大小写之分的字母（俄文、
  /// 带重音的拉丁字母等）时，返回逐字列出大小写的 GLOB 模式；否则返回 null。
  static String? _caseInsensitiveGlob(String term) {
    String upper(int rune) => String.fromCharCode(rune).toUpperCase();
    if (!term.runes.any((r) => r > 0x7f && upper(r).runes.first != r)) {
      return null;
    }
    final pattern = StringBuffer('*');
    for (final rune in term.runes) {
      final lower = String.fromCharCode(rune);
      final variant = upper(rune);
      final hasVariant = variant != lower && variant.runes.length == 1;
      pattern.write(
        hasVariant
            ? '[$lower$variant]'
            : '*?['.contains(lower)
            ? '[$lower]'
            : lower,
      );
    }
    return (pattern..write('*')).toString();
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

  /// 超过这个大小的块先只看头尾：带内嵌图片的块一条就有几 MB，整条读出来
  /// 既卡界面又常驻内存。
  static const int _kLargeBlockBytes = 64 * 1024;

  /// Blocks of every message in [messageIds] for display, grouped by message:
  /// large images come back as [ImageBlockStorage.isStored] blocks without
  /// their data. Queried in batches because SQLite caps the number of bound
  /// variables per statement.
  Future<Map<String, List<MessageBlock>>> getDisplayByMessageIds(
    List<String> messageIds,
  ) async {
    const batchSize = 500;
    const isLarge = 'octet_length(data) > $_kLargeBlockBytes';
    // (消息 id, 块 id, 块)；块为 null 表示要整条读取。
    final found = <(String, String, MessageBlock?)>[];
    for (var i = 0; i < messageIds.length; i += batchSize) {
      final batch = messageIds.skip(i).take(batchSize).toList();
      final rows = await customSelect(
        'SELECT id, message_id, $isLarge AS large, '
        'CASE WHEN $isLarge THEN substr(data, 1, 8192) ELSE data END AS head, '
        'CASE WHEN $isLarge THEN substr(data, -32) END AS tail '
        'FROM message_block_rows '
        'WHERE message_id IN (${List.filled(batch.length, '?').join(',')})',
        variables: [for (final id in batch) Variable<String>(id)],
        readsFrom: {messageBlockRows},
      ).get();
      for (final row in rows) {
        final head = row.read<String>('head');
        found.add((
          row.read<String>('message_id'),
          row.read<String>('id'),
          !row.read<bool>('large')
              ? const MessageBlockConverter().fromSql(head)
              : row.read<String>('tail').endsWith('"type":"image"}')
              ? _storedImageFrom(head)
              : null,
        ));
      }
    }

    final whole = <String, MessageBlock>{};
    final missing = [
      for (final (_, id, block) in found)
        if (block == null) id,
    ];
    for (var i = 0; i < missing.length; i += batchSize) {
      final batch = missing.skip(i).take(batchSize).toList();
      for (final block in await getByIds(batch)) {
        whole[block.id] = block;
      }
    }

    final byMessage = <String, List<MessageBlock>>{};
    for (final (messageId, id, block) in found) {
      final resolved = block ?? whole[id];
      if (resolved != null) (byMessage[messageId] ??= []).add(resolved);
    }
    return byMessage;
  }

  /// 用大图块 JSON 的开头拼出不带图片数据的块。字段顺序由序列化代码固定，
  /// 数据总在这几个键之后；对不上就返回 null，改为整条读取。
  static ImageBlock? _storedImageFrom(String head) {
    const dataUrl = '"url":"data:';
    final cuts = [
      for (final key in const [dataUrl, '"base64Data":"', '"file":{'])
        if (head.indexOf(key) case final at when at > 0) at,
    ];
    if (cuts.isEmpty) return null;
    final cut = cuts.reduce(math.min);
    final inUrl = head.startsWith(dataUrl, cut);
    try {
      final json =
          jsonDecode('${head.substring(0, cut)}"type":"image"}')
              as Map<String, dynamic>;
      json['url'] = inUrl ? kStoredImageUrl : '';
      if (inUrl) {
        json['mimeType'] =
            RegExp(r'data:([^;,"]+)').matchAsPrefix(head, cut + 7)?.group(1) ??
            'image/png';
      }
      final block = MessageBlock.fromJson(json);
      return block is ImageBlock ? block : null;
    } on Object catch (_) {
      return null;
    }
  }

  /// The base64 of image block [id] (no `data:` prefix), or null when it
  /// carries no inline data.
  Future<String?> getStoredImage(String id) async {
    final row = await customSelect(
      "SELECT COALESCE(NULLIF(json_extract(data, '\$.base64Data'), ''), "
      "NULLIF(json_extract(data, '\$.file.base64Data'), ''), "
      "json_extract(data, '\$.url')) AS source "
      'FROM message_block_rows WHERE id = ?1',
      variables: [Variable<String>(id)],
      readsFrom: {messageBlockRows},
    ).getSingleOrNull();
    final source = row?.readNullable<String>('source') ?? '';
    if (source.isEmpty || source.startsWith('http')) return null;
    return source.startsWith('data:')
        ? source.substring(source.indexOf(',') + 1)
        : source;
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
