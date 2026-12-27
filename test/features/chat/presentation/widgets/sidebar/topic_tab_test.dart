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

  Future<void> dragUntil(WidgetTester tester, String from, Finder to) async {
    final start = tester.getCenter(find.text(from));
    for (var i = 0; i < 80 && to.hitTestable().evaluate().isEmpty; i++) {
      await tester.dragFrom(start, const Offset(0, -120));
      await tester.pumpAndSettle();
    }
    expect(to.hitTestable(), findsOneWidget);
  }

  testWidgets('滑动未分组话题时，分组和底部计数一直留在原处', (tester) async {
    await pumpTab(tester, grouped: 2, ungrouped: 60);
    expect(tester.takeException(), isNull);
    final group = tester.getRect(find.text('大分组'));
    final label = tester.getRect(find.text('未分组话题'));
    final count = tester.getRect(find.text('共 62 个话题'));

    await dragUntil(tester, '散话题 1', find.text('散话题 59'));
    expect(tester.getRect(find.text('大分组').hitTestable()), group);
    expect(find.text('分组话题 1').hitTestable(), findsOneWidget);
    expect(tester.getRect(find.text('未分组话题')), label);
    expect(tester.getRect(find.text('共 62 个话题')), count);
  });

  testWidgets('分组展开后很高时在自己的区域里滑，不挤掉下面的话题', (tester) async {
    await pumpTab(tester, grouped: 30, ungrouped: 20);
    expect(tester.takeException(), isNull);
    expect(find.text('散话题 0').hitTestable(), findsOneWidget);
    expect(find.text('共 50 个话题').hitTestable(), findsOneWidget);

    await dragUntil(tester, '分组话题 1', find.text('分组话题 29'));
    expect(find.text('散话题 0').hitTestable(), findsOneWidget);
    await dragUntil(tester, '散话题 1', find.text('散话题 19'));
    expect(find.text('分组话题 29').hitTestable(), findsOneWidget);
  });

  testWidgets('全部话题都在分组里时，分组区可以用满高度', (tester) async {
    await pumpTab(tester, grouped: 30, ungrouped: 0);
    expect(tester.takeException(), isNull);
    expect(tester.getRect(find.text('未分组话题')).top, greaterThan(400));
    expect(find.text('共 30 个话题').hitTestable(), findsOneWidget);
    await dragUntil(tester, '分组话题 1', find.text('分组话题 29'));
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
