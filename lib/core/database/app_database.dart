import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:aetherlink_flutter/core/database/app_settings_dao.dart';
import 'package:aetherlink_flutter/core/database/app_settings_table.dart';
import 'package:aetherlink_flutter/core/database/perf_query_interceptor.dart';

import 'package:aetherlink_flutter/features/agent/data/datasources/local/agent_converters.dart';
import 'package:aetherlink_flutter/features/agent/data/datasources/local/agent_dao.dart';
import 'package:aetherlink_flutter/features/agent/data/datasources/local/agent_tables.dart';
// 智能体 profile/task 以 JSON blob 存储（converter 值类型），事件解码在 DAO 层。
import 'package:aetherlink_flutter/features/agent/domain/agent_profile.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_task.dart';
import 'package:aetherlink_flutter/features/chat/data/datasources/local/assistant_dao.dart';
import 'package:aetherlink_flutter/features/chat/data/datasources/local/assistants_table.dart';
import 'package:aetherlink_flutter/features/chat/data/datasources/local/group_dao.dart';
import 'package:aetherlink_flutter/features/chat/data/datasources/local/groups_table.dart';
import 'package:aetherlink_flutter/features/chat/data/datasources/local/message_block_dao.dart';
import 'package:aetherlink_flutter/features/chat/data/datasources/local/message_blocks_table.dart';
import 'package:aetherlink_flutter/features/chat/data/datasources/local/message_dao.dart';
import 'package:aetherlink_flutter/features/chat/data/datasources/local/messages_table.dart';
import 'package:aetherlink_flutter/features/chat/data/datasources/local/model_converters.dart';
import 'package:aetherlink_flutter/features/chat/data/message_tree_backfill.dart';
import 'package:aetherlink_flutter/features/chat/data/datasources/local/topic_dao.dart';
import 'package:aetherlink_flutter/features/chat/data/datasources/local/topics_table.dart';
// Domain entities persisted as JSON blobs. The generated `app_database.g.dart`
// part references these types (column converters / row data classes), so they
// must be in this library's scope — see the carve-out in
// `test/architecture/import_boundaries_test.dart`.
import 'package:aetherlink_flutter/features/chat/domain/entities/message.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_block.dart';
import 'package:aetherlink_flutter/features/knowledge/data/datasources/local/knowledge_converters.dart';
import 'package:aetherlink_flutter/features/knowledge/data/datasources/local/knowledge_dao.dart';
import 'package:aetherlink_flutter/features/knowledge/data/datasources/local/knowledge_tables.dart';
// Persisted via a converter in [KnowledgeBaseRows]; the generated part
// references the converter's value type.
import 'package:aetherlink_flutter/features/knowledge/domain/knowledge_scope.dart';
import 'package:aetherlink_flutter/features/memory/data/datasources/local/memories_table.dart';
import 'package:aetherlink_flutter/features/memory/data/datasources/local/memory_converters.dart';
import 'package:aetherlink_flutter/features/memory/data/datasources/local/memory_dao.dart';
import 'package:aetherlink_flutter/features/memory/data/datasources/local/memory_history_table.dart';
// Persisted as a JSON blob in [MemoryRows]; the generated part references the
// converter's row data type.
import 'package:aetherlink_flutter/features/memory/domain/memory_item.dart';
import 'package:aetherlink_flutter/features/models/data/datasources/local/model_provider_converters.dart';
import 'package:aetherlink_flutter/features/models/data/datasources/local/provider_dao.dart';
import 'package:aetherlink_flutter/features/models/data/datasources/local/providers_table.dart';
import 'package:aetherlink_flutter/features/world_book/data/datasources/local/world_book_converters.dart';
import 'package:aetherlink_flutter/features/world_book/data/datasources/local/world_book_dao.dart';
import 'package:aetherlink_flutter/features/world_book/data/datasources/local/world_book_tables.dart';
// 世界书整本存 JSON blob（[WorldBookRows.data]），生成的 part 引用其值类型。
import 'package:aetherlink_flutter/features/world_book/domain/world_book.dart';
import 'package:aetherlink_flutter/shared/domain/assistant.dart';
import 'package:aetherlink_flutter/shared/domain/group.dart';
import 'package:aetherlink_flutter/shared/domain/model_provider.dart';
import 'package:aetherlink_flutter/shared/domain/topic.dart';

part 'app_database.g.dart';

/// The single application Drift database (one SQLite file for the whole app).
///
/// This is the persistence composition root: a single SQLite database has to
/// aggregate every feature's tables and DAOs, which live in their owning
/// feature's `data` layer. The generated part references those table/DAO
/// definitions and the (pure-Dart) domain entities they persist as JSON blobs,
/// so this `core` library imports both — the database equivalent of how `app/`
/// wires up features. See the documented carve-out in
/// `test/architecture/import_boundaries_test.dart`.
@DriftDatabase(
  tables: [
    TopicRows,
    MessageRows,
    MessageBlockRows,
    AssistantRows,
    ProviderRows,
    GroupRows,
    AppSettingRows,
    MemoryRows,
    MemoryHistoryRows,
    KnowledgeBaseRows,
    KnowledgeItemRows,
    KnowledgeContentRows,
    KbChunkRows,
    KbEmbeddingRows,
    AgentProfileRows,
    AgentTaskRows,
    AgentEventRows,
    WorldBookRows,
  ],
  daos: [
    TopicDao,
    MessageDao,
    MessageBlockDao,
    AssistantDao,
    ProviderDao,
    GroupDao,
    AppSettingDao,
    MemoryDao,
    KnowledgeDao,
    AgentDao,
    WorldBookDao,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.e);

  /// Opens the on-device database file (`aetherlink.sqlite` under the app
  /// documents directory).
  AppDatabase.open() : super(_openConnection());

  @override
  int get schemaVersion => 20;

  // SQLite can't ALTER a table-level CHECK/FK onto an existing table, but a
  // partial UNIQUE index CAN be created on one. This enforces the single-root
  // invariant (at most one role='root' row per topic) at the storage layer.
  //
  // It is scoped to `role='root'` rather than `parent_id IS NULL`: unlike
  // Cherry (whose CHECK makes null-parent ⇔ root), our content messages can
  // legitimately carry a null parentId — flat rows pre-backfill and, crucially,
  // old backups restored straight via the DAO — so a `parent_id IS NULL` index
  // would wrongly reject the second such row. `role='root'` constrains exactly
  // the roots and nothing else.
  static const String _rootUniqueIndexSql =
      'CREATE UNIQUE INDEX IF NOT EXISTS message_topic_root_uniq '
      "ON message_rows (topic_id) WHERE role = 'root'";

  // v1 → v2 adds the model-provider store ([ProviderRows]); v2 → v3 adds the
  // sidebar group store ([GroupRows]); v3 → v4 adds the key/value preferences
  // store ([AppSettingRows], the port of the web `dexieStorage` settings). The
  // one-time IndexedDB (`aetherlink-db-new` v9) → SQLite data import remains a
  // separate cross-cutting task (see docs/ROADMAP.md). v4 → v5 adds the
  // long-term memory store ([MemoryRows]); v5 → v6 adds the memory audit log
  // ([MemoryHistoryRows]). v6 → v7 promotes the message-tree columns
  // (parentId / role / siblingsGroupId / createdAt) from the JSON blob to real
  // columns on [MessageRows] and adds the parentId lookup index — PR-1 of the
  // message-tree refactor (see docs/design/message-tree-model-design.md). It
  // only adds columns + index; backfill, the single-root partial-unique index
  // and read-path switch land in later PRs. v7 → v8 backfills existing data
  // into the tree shape (PR-2): a virtual root per topic + parentId /
  // siblingsGroupId / activeNodeId, via [backfillMessageTree]. The single-root
  // partial-unique index is deliberately deferred to PR-3 — until the write
  // path attaches new messages to the tree, a freshly-sent message would still
  // have parentId=null and collide with the (also-null-parent) root under that
  // index.
  // v8 → v9 (PR-5 follow-up): repairs the tree (single root + re-attach any
  // legacy NULL-parent content messages) then creates the single-root partial
  // unique index. Repair-then-constrain is the standard recipe for adding a
  // constraint to an existing table without a 12-step rebuild.
  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      // @TableIndex can't express a partial (WHERE) unique index, so add it here.
      await customStatement(_rootUniqueIndexSql);
      await _createKbChunkFts();
    },
    onUpgrade: (m, from, to) async {
      if (from < 2) {
        await m.createTable(providerRows);
      }
      if (from < 3) {
        await m.createTable(groupRows);
      }
      if (from < 4) {
        await m.createTable(appSettingRows);
      }
      if (from < 5) {
        await m.createTable(memoryRows);
      }
      if (from < 6) {
        await m.createTable(memoryHistoryRows);
      }
      if (from < 7) {
        await _addColumnIfAbsent(m, messageRows, messageRows.parentId);
        await _addColumnIfAbsent(m, messageRows, messageRows.role);
        await _addColumnIfAbsent(m, messageRows, messageRows.siblingsGroupId);
        await _addColumnIfAbsent(m, messageRows, messageRows.createdAt);
        // @TableIndex 只在 createTable/createAll 时建；对已存在的表手动建索引。
        await customStatement(
          'CREATE INDEX IF NOT EXISTS idx_messages_parent_id '
          'ON message_rows (parent_id)',
        );
      }
      if (from < 8) {
        // 回填存量数据为树形：建虚拟根 + parentId/siblingsGroupId + activeNodeId。
        // 非破坏性（不删旧字段）、幂等（已有根的话题跳过），失败可由回退代码恢复。
        await backfillMessageTree(this);
      }
      if (from < 9) {
        // 先修复数据（单根 + 重挂 NULL-parent 残留），再建单根偏唯一索引。
        await repairMessageTree(this);
        await customStatement(_rootUniqueIndexSql);
      }
      if (from < 10) {
        // 知识库 P0 骨架：权威三表 + 关键词检索用的 kb_chunk
        // （见 docs/知识库功能-设计构想.md §4）。
        await m.createTable(knowledgeBaseRows);
        await m.createTable(knowledgeItemRows);
        await m.createTable(knowledgeContentRows);
        await m.createTable(kbChunkRows);
      }
      if (from < 11) {
        // 知识库 P1 向量层（见 docs/知识库功能-设计构想.md §4.3）：新增按
        // embeddingKey 去重的持久向量表，并给 kb_chunk 补 embeddingKey 外键列。
        await m.createTable(kbEmbeddingRows);
        await _addColumnIfAbsent(m, kbChunkRows, kbChunkRows.embeddingKey);
      }
      if (from < 12) {
        // 知识库 P3c workspace 目录源（见 docs/知识库功能-设计构想.md §8.1）：给
        // knowledge_item 补来源指纹列，供 workspace 条目做 staleness 检测。
        await _addColumnIfAbsent(
          m,
          knowledgeItemRows,
          knowledgeItemRows.sourceFingerprint,
        );
      }
      if (from < 13) {
        // 知识库 P3e 云端预处理轨（见 docs/知识库功能-设计构想.md §5.2）：给
        // knowledge_base 补库级文件预处理器 id 列，为空走本地解析轨。
        await _addColumnIfAbsent(
          m,
          knowledgeBaseRows,
          knowledgeBaseRows.fileProcessorId,
        );
      }
      if (from < 14) {
        // 知识库分组（功能缺口⑦）：给 knowledge_base 补分组名列，为空表示未分组。
        await _addColumnIfAbsent(
          m,
          knowledgeBaseRows,
          knowledgeBaseRows.groupName,
        );
      }
      if (from < 15) {
        // 知识库回收站（功能缺口⑩）：给 knowledge_item 补软删除时间戳列。
        await _addColumnIfAbsent(
          m,
          knowledgeItemRows,
          knowledgeItemRows.deletedAt,
        );
      }
      if (from < 16) {
        // 检索结果重排序（功能缺口⑥）：给 knowledge_base 补重排模型 key 列。
        await _addColumnIfAbsent(
          m,
          knowledgeBaseRows,
          knowledgeBaseRows.rerankModelKey,
        );
      }
      if (from < 17) {
        // 智能体模式落库（docs/智能体/智能体模式-设计初稿.md §4.3）：
        // 档案/话题/事件流三表，独立于 chat 表。索引对已存在库手动建
        // （@TableIndex 只在 createAll 时建，同 v7 的做法）。
        await m.createTable(agentProfileRows);
        await m.createTable(agentTaskRows);
        await m.createTable(agentEventRows);
        await customStatement(
          'CREATE INDEX IF NOT EXISTS idx_agent_tasks_profile_id '
          'ON agent_task_rows (profile_id)',
        );
        await customStatement(
          'CREATE INDEX IF NOT EXISTS idx_agent_events_task_seq '
          'ON agent_event_rows (task_id, seq)',
        );
      }
      if (from < 18) {
        // 知识库对齐 CS：① 自定义分隔符切块（knowledge_base 补 chunkStrategy /
        // chunkSeparator 列）；② FTS5 BM25 全文索引（trigram 分词，触发器随
        // kb_chunk 增删改同步，并回填存量切块）。
        await _addColumnIfAbsent(
          m,
          knowledgeBaseRows,
          knowledgeBaseRows.chunkStrategy,
        );
        await _addColumnIfAbsent(
          m,
          knowledgeBaseRows,
          knowledgeBaseRows.chunkSeparator,
        );
        await _createKbChunkFts();
      }
      if (from < 19) {
        // 智能体事件流 watch 优化：补行版本号列（rev），轻量投影据此
        // 判定原位更新（seq/createdAt 不变），存量行默认 0。
        await _addColumnIfAbsent(m, agentEventRows, agentEventRows.rev);
      }
      if (from < 20) {
        // 世界书（docs/worldbook_porting_plan.md §2.1）：一本书一行，条目随书
        // 存 JSON blob；sortOrder / groupName 独立成列便于排序与分组。
        await m.createTable(worldBookRows);
      }
    },
  );

  /// 建 kb_chunk 的 FTS5 BM25 全文索引（trigram 分词，支持 CJK 子串匹配），
  /// 用触发器跟随 `kb_chunk_rows` 增删改同步，并回填存量切块。幂等可重跑。
  /// trigram 需 SQLite ≥ 3.34；不支持时静默降级（检索层会回退到子串扫描）。
  Future<void> _createKbChunkFts() async {
    try {
      await customStatement(
        'CREATE VIRTUAL TABLE IF NOT EXISTS kb_chunk_fts USING fts5('
        "content, chunk_id UNINDEXED, base_id UNINDEXED, tokenize='trigram')",
      );
      await customStatement(
        'CREATE TRIGGER IF NOT EXISTS kb_chunk_fts_ai '
        'AFTER INSERT ON kb_chunk_rows BEGIN '
        'INSERT INTO kb_chunk_fts(content, chunk_id, base_id) '
        'VALUES (new.content, new.chunk_id, new.base_id); END',
      );
      await customStatement(
        'CREATE TRIGGER IF NOT EXISTS kb_chunk_fts_ad '
        'AFTER DELETE ON kb_chunk_rows BEGIN '
        'DELETE FROM kb_chunk_fts WHERE chunk_id = old.chunk_id; END',
      );
      await customStatement(
        'CREATE TRIGGER IF NOT EXISTS kb_chunk_fts_au '
        'AFTER UPDATE OF content ON kb_chunk_rows BEGIN '
        'DELETE FROM kb_chunk_fts WHERE chunk_id = old.chunk_id; '
        'INSERT INTO kb_chunk_fts(content, chunk_id, base_id) '
        'VALUES (new.content, new.chunk_id, new.base_id); END',
      );
      await customStatement(
        'INSERT INTO kb_chunk_fts(content, chunk_id, base_id) '
        'SELECT c.content, c.chunk_id, c.base_id FROM kb_chunk_rows c '
        'WHERE NOT EXISTS '
        '(SELECT 1 FROM kb_chunk_fts f WHERE f.chunk_id = c.chunk_id)',
      );
    } catch (_) {
      // 旧 SQLite 无 trigram 分词器时跳过；关键词检索保持 instr 子串路径。
    }
  }

  /// 加列前先查 pragma_table_info，列已存在则跳过。迁移不在单个事务里执行，
  /// 若某次启动在迁移中途被打断，user_version 仍是旧值但部分列已加上，
  /// 下次重跑同一步时裸 ALTER TABLE 会抛 duplicate column 并永久卡死；
  /// 按列存在性检查让每一步都幂等、可续跑。
  Future<void> _addColumnIfAbsent(
    Migrator m,
    TableInfo<Table, dynamic> table,
    GeneratedColumn column,
  ) async {
    final exists = await customSelect(
      'SELECT 1 FROM pragma_table_info(?1) WHERE name = ?2',
      variables: [
        Variable<String>(table.actualTableName),
        Variable<String>(column.name),
      ],
    ).get();
    if (exists.isEmpty) {
      await m.addColumn(table, column);
    }
  }

  static QueryExecutor _openConnection() {
    return LazyDatabase(() async {
      final dir = await getApplicationDocumentsDirectory();
      final file = File(p.join(dir.path, 'aetherlink.sqlite'));
      return NativeDatabase.createInBackground(
        file,
        setup: (db) {
          // 目前多个功能各自 open() 同一个库文件（见 model_providers.dart 的
          // single-DB seam 注释），两个连接并发写会抛 "database is locked (code 5)"。
          // busy_timeout 让获取锁失败时等待重试而非立即报错；WAL 允许读写并发、
          // 进一步降低锁竞争。两者都通过本方法作用到每个连接。
          db.execute('PRAGMA busy_timeout = 5000;');
          db.execute('PRAGMA journal_mode = WAL;');
        },
      ).interceptWith(PerfQueryInterceptor());
    });
  }
}
