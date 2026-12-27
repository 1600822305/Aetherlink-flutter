import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/core/database/app_database.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_providers.dart';
import 'package:aetherlink_flutter/features/chat/application/sidebar_controllers.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/sidebar/tabs/topic_tab.dart';
import 'package:aetherlink_flutter/shared/domain/assistant.dart';
import 'package:aetherlink_flutter/shared/domain/group.dart';
import 'package:aetherlink_flutter/shared/domain/topic.dart';

void main() {
  Topic topic(String id, String name) => Topic(
    id: id,
    assistantId: 'a',
    name: name,
    createdAt: DateTime(2026),
    updatedAt: DateTime(2026),
  );

  Future<void> pumpTab(
    WidgetTester tester, {
    required int grouped,
    required int ungrouped,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 640);
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final inGroup = [for (var i = 0; i < grouped; i++) topic('g$i', '分组话题 $i')];
    final others = [for (var i = 0; i < ungrouped; i++) topic('u$i', '散话题 $i')];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWith((ref) => db),
          debugChatSeedProvider.overrideWith((ref) async {}),
          currentAssistantProvider.overrideWithValue(
            const Assistant(id: 'a', name: '助手'),
          ),
          currentAssistantTopicsProvider.overrideWithValue([
            ...inGroup,
            ...others,
          ]),
          ungroupedTopicsProvider.overrideWithValue(others),
          topicGroupsProvider('a').overrideWithValue([
            if (grouped > 0)
              Group(
                id: 'g',
                name: '大分组',
                type: GroupType.topic,
                assistantId: 'a',
                items: [for (final t in inGroup) t.id],
              ),
          ]),
        ],
        child: const MaterialApp(home: Scaffold(body: TopicTab())),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('展开的分组超过一屏时，能滚到最后一个未分组话题', (tester) async {
    await pumpTab(tester, grouped: 30, ungrouped: 20);
    expect(tester.takeException(), isNull);
    expect(find.text('散话题 19'), findsNothing);

    await tester.scrollUntilVisible(
      find.text('共 50 个话题'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('散话题 19').hitTestable(), findsOneWidget);
  });

  testWidgets('未分组话题很多时只构建可见的', (tester) async {
    await pumpTab(tester, grouped: 0, ungrouped: 500);
    expect(tester.takeException(), isNull);
    expect(find.text('散话题 0'), findsOneWidget);
    expect(
      find.textContaining('散话题', skipOffstage: false).evaluate().length,
      lessThan(40),
    );
  });
}
