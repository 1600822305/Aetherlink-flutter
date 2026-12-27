import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/core/database/app_database.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_providers.dart';
import 'package:aetherlink_flutter/features/chat/application/send/turn_finisher.dart';
import 'package:aetherlink_flutter/features/chat/data/repositories/chat_repository_impl.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_role.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_status.dart';
import 'package:aetherlink_flutter/shared/domain/topic.dart';

/// 预览刷新读完消息、还没写回话题时，插入一次 [duringRead]。
class _RacingRepo extends ChatRepositoryImpl {
  _RacingRepo(super.db);

  Future<void> Function()? duringRead;

  @override
  Future<List<Message>> getMessagesByTopicId(String topicId) async {
    final messages = await super.getMessagesByTopicId(topicId);
    final hook = duringRead;
    duringRead = null;
    await hook?.call();
    return messages;
  }
}

void main() {
  late AppDatabase db;
  late _RacingRepo repo;
  late ProviderContainer container;
  late TurnFinisher finisher;
  final start = DateTime.utc(2026, 12, 27);

  Message message(String id, MessageRole role, int second, {String? askId}) =>
      Message(
        id: id,
        role: role,
        assistantId: 'a',
        topicId: 't',
        createdAt: start.add(Duration(seconds: second)),
        status: MessageStatus.success,
        askId: askId,
      );

  Future<void> addTurn(int n) async {
    await repo.saveMessage(message('u$n', MessageRole.user, n * 2));
    await repo.saveMessage(
      message('r$n', MessageRole.assistant, n * 2 + 1, askId: 'u$n'),
    );
  }

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = _RacingRepo(db);
    container = ProviderContainer(
      overrides: [chatRepositoryProvider.overrideWithValue(repo)],
    );
    final provider = Provider(
      (ref) => TurnFinisher(
        () => ref,
        repo: () => repo,
        assistantId: () => 'a',
        topicId: () => 't',
        emitSuggestions: (_, _) {},
      ),
    );
    finisher = container.read(provider);
    await repo.saveTopic(
      Topic(
        id: 't',
        assistantId: 'a',
        name: 'T',
        createdAt: start,
        updatedAt: start,
      ),
    );
    await addTurn(1);
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  test('a turn sent while the preview refreshes stays on the branch', () async {
    repo.duringRead = () => addTurn(2);
    await finisher.refreshTopicPreview();

    expect((await repo.getTopic('t'))!.activeNodeId, 'r2');
    await addTurn(3);
    expect((await repo.getMessage('u3'))!.parentId, 'r2');
    expect((await repo.getBranchMessages('t')).map((m) => m.id), [
      'u1',
      'r1',
      'u2',
      'r2',
      'u3',
      'r3',
    ]);
  });

  test(
    'a rename during the refresh survives and the preview is saved',
    () async {
      repo.duringRead = () async {
        final topic = (await repo.getTopic('t'))!;
        await repo.saveTopic(
          topic.copyWith(name: 'Renamed', isNameManuallyEdited: true),
        );
      };
      await finisher.refreshTopicPreview();

      final topic = (await repo.getTopic('t'))!;
      expect(topic.name, 'Renamed');
      expect(topic.isNameManuallyEdited, isTrue);
      expect(topic.messageCount, 2);
    },
  );
}
