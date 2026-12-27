import 'dart:math';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/core/database/app_database.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_providers.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_search_controller.dart';
import 'package:aetherlink_flutter/features/chat/data/repositories/chat_repository_impl.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_block.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_block_status.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_role.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_status.dart';
import 'package:aetherlink_flutter/features/chat/domain/search/chat_search.dart';
import 'package:aetherlink_flutter/shared/domain/topic.dart';

void main() {
  late AppDatabase db;
  late ChatRepositoryImpl repo;
  late ProviderContainer container;
  final start = DateTime.utc(2026);
  final topics = <Topic>[];
  final messages = <Message>[];
  final texts = <ChatSearchableText>[];

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = ChatRepositoryImpl(db);
    container = ProviderContainer(
      overrides: [chatRepositoryProvider.overrideWithValue(repo)],
    );
    topics.clear();
    messages.clear();
    texts.clear();
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<void> addTopic(String id, String name) async {
    final topic = Topic(
      id: id,
      assistantId: 'a',
      name: name,
      createdAt: start.add(Duration(days: topics.length)),
      updatedAt: start,
    );
    topics.add(topic);
    await repo.saveTopic(topic);
  }

  Future<void> addMessages(String topicId, List<List<String>> contents) async {
    final from = messages.length;
    final added = <Message>[];
    final blocks = <MessageBlock>[];
    for (final (i, parts) in contents.indexed) {
      final id = 'm${from + i}';
      added.add(
        Message(
          id: id,
          role: i.isEven ? MessageRole.user : MessageRole.assistant,
          assistantId: 'a',
          topicId: topicId,
          createdAt: start.add(Duration(minutes: from + i)),
          status: MessageStatus.success,
          blocks: [for (final (k, _) in parts.indexed) 'b-$id-$k'],
        ),
      );
      for (final (k, content) in parts.indexed) {
        texts.add((messageId: id, content: content));
        blocks.add(
          MessageBlock.mainText(
            id: 'b-$id-$k',
            messageId: id,
            status: MessageBlockStatus.success,
            createdAt: start,
            content: content,
          ),
        );
      }
    }
    messages.addAll(added);
    await repo.saveMessages(added);
    await repo.saveMessageBlocks(blocks);
  }

  Future<ChatSearchResultSet> search(
    String query, [
    ChatSearchMode mode = ChatSearchMode.and,
  ]) => container.read(
    chatSearchResultsProvider(
      ChatSearchRequest(query: query, mode: mode),
    ).future,
  );

  /// 把整个库交给 Dart 逐条匹配，作为标准答案。
  ChatSearchResultSet fullScan(String query, ChatSearchMode mode) =>
      runChatSearch(
        query: parseQuery(query),
        topics: topics,
        messages: messages,
        mainTexts: texts,
        mode: mode,
      );

  List<Object?> summary(ChatSearchResultSet set) => [
    set.total,
    set.truncated,
    for (final hit in set.hits)
      (
        hit.id,
        hit.score,
        hit.snippet,
        [for (final r in hit.matchRanges) '${r.start}-${r.end}'].join(','),
      ),
  ];

  test('结果与逐条扫描全库完全一致', () async {
    const words = [
      '数据库',
      '性能',
      'Flutter',
      'flutter',
      'WIDGET',
      '的',
      '列表',
      'a%b',
      'c_d',
      r'back\slash',
      '"quoted"',
      "it's",
      '\n',
      '😀',
      'Ünï',
      'ПРИВЕТ',
      'привет',
      '[x]',
      'star*',
      'what?',
    ];
    final rnd = Random(3);
    for (var t = 0; t < 6; t++) {
      await addTopic('t$t', '${words[t]} 话题 $t');
      await addMessages('t$t', [
        for (var i = 0; i < 90; i++)
          [
            for (var k = 0; k <= rnd.nextInt(3); k++)
              [
                for (var w = 0; w < rnd.nextInt(30); w++)
                  words[rnd.nextInt(words.length)],
              ].join(rnd.nextBool() ? ' ' : ''),
          ],
      ]);
    }
    for (final query in [
      'flutter',
      '数据库 性能',
      '"列表 的" widget',
      'a%b',
      'c_d',
      r'back\slash',
      "it's",
      '😀',
      'привет',
      'ÜNÏ',
      '[x]',
      'star* what?',
      '没有这个词',
    ]) {
      for (final mode in ChatSearchMode.values) {
        final expected = fullScan(query, mode);
        // 非 ASCII 大小写的词在 SQL 里不计次数，截断时留下的可能不是同一批。
        if (expected.truncated && (query == 'привет' || query == 'ÜNÏ')) {
          continue;
        }
        expect(
          summary(await search(query, mode)),
          summary(expected),
          reason: '$query $mode',
        );
      }
    }
  });

  test('命中太多时保留最相关的，总数不受截断影响', () async {
    await addTopic('t', '普通话题');
    await addMessages('t', [
      for (var i = 0; i < 500; i++) ['关键词 ' * (i == 3 ? 5 : 1)],
    ]);
    final result = await search('关键词');
    expect(result.total, 500);
    expect(result.truncated, isTrue);
    expect(result.hits, hasLength(kChatSearchDefaultMaxResults));
    expect(result.hits.first.messageId, 'm3');
    expect(result.hits[1].messageId, 'm499');
    expect(summary(result), summary(fullScan('关键词', ChatSearchMode.and)));
  });

  test('只搜正文，不搜思考、图片，也不搜没有话题的孤儿消息', () async {
    await addTopic('t', '话题');
    await addMessages('t', [
      ['hello'],
      ['other'],
    ]);
    await repo.saveMessageBlocks([
      MessageBlock.thinking(
        id: 'think',
        messageId: 'm1',
        status: MessageBlockStatus.success,
        createdAt: start,
        content: 'hello',
      ),
      MessageBlock.image(
        id: 'img',
        messageId: 'm1',
        status: MessageBlockStatus.success,
        createdAt: start,
        url: 'hello',
        mimeType: 'image/png',
      ),
    ]);
    await addMessages('gone', [
      ['hello'],
    ]);
    final result = await search('hello');
    expect(result.hits.map((h) => h.messageId), ['m0']);
    expect(result.total, 1);
  });

  test('空查询不碰数据库', () async {
    expect((await search('   ')).hits, isEmpty);
    expect((await search('""')).hits, isEmpty);
  });
}
