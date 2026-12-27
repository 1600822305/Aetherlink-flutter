import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/app/di/agent_browser_access.dart';
import 'package:aetherlink_flutter/app/di/model_access.dart';
import 'package:aetherlink_flutter/core/database/app_database.dart';
import 'package:aetherlink_flutter/core/database/database_provider.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_providers.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_event.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_task.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/event_stream/event_stream_page.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/event_stream/tiles/assistant_text_tile.dart';
import 'package:aetherlink_flutter/shared/widgets/auto_scroll_controller.dart';

final _at = DateTime(2026);

/// 正文被读取就说明这一行真的构建过。
class _CountedText extends AssistantTextEvent {
  const _CountedText({
    required super.id,
    required super.seq,
    required super.at,
    required super.text,
  });

  static final built = <String>{};

  @override
  String get text {
    built.add(id);
    return super.text;
  }
}

AgentTask _task(String id) => AgentTask(
  id: id,
  profileId: 'p',
  title: id,
  workspaceId: 'w',
  workspaceName: 'w',
  status: AgentTaskStatus.done,
  mode: AgentSessionMode.code,
  createdAt: _at,
  updatedAt: _at,
);

AgentEvent _reply(String prefix, int i) => _CountedText(
  id: '$prefix$i',
  seq: i,
  at: _at,
  text: '回复 $prefix$i\n\n${'这一行有不同的高度。\n\n' * (i % 4)}',
);

List<AgentEvent> _replies(String prefix, int count) => [
  for (var i = 0; i < count; i++) _reply(prefix, i),
];

void main() {
  late StreamController<List<AgentEvent>> events;
  late ValueNotifier<String> taskId;

  setUp(() => _CountedText.built.clear());

  Future<void> settle(WidgetTester tester, [int frames = 20]) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 30));
    }
  }

  Future<ScrollPosition> open(
    WidgetTester tester,
    List<AgentEvent> initial, {
    List<AgentEvent> other = const [],
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    events = StreamController<List<AgentEvent>>.broadcast();
    addTearDown(events.close);
    taskId = ValueNotifier('t');
    addTearDown(taskId.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          appCurrentModelProvider.overrideWith((ref) async => null),
          agentTasksProvider.overrideWithBuild(
            (ref, notifier) => [_task('t'), _task('other')],
          ),
          agentTaskEventsProvider('t').overrideWith((ref) => events.stream),
          agentTaskEventsProvider(
            'other',
          ).overrideWith((ref) => Stream.value(other)),
          agentBrowserHandoffsProvider.overrideWithBuild(
            (ref, notifier) => const [],
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: taskId,
              builder: (_, id, _) => EventStreamPage(taskId: id),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    events.add(initial);
    await settle(tester);
    return tester
        .widget<Scrollable>(
          find.byWidgetPredicate(
            (w) =>
                w is Scrollable && w.controller is AutoFollowScrollController,
          ),
        )
        .controller!
        .position;
  }

  ({String id, double top}) visibleRow(WidgetTester tester) {
    for (final element in find.byType(AssistantTextTile).evaluate()) {
      final rect = tester.getRect(find.byElementPredicate((e) => e == element));
      if (rect.top <= 300 && rect.bottom > 300) {
        return (
          id: (element.widget as AssistantTextTile).event.id,
          top: rect.top,
        );
      }
    }
    throw StateError('y=300 处没有消息');
  }

  Finder row(String id) =>
      find.byWidgetPredicate((w) => w is AssistantTextTile && w.event.id == id);

  testWidgets('打开很长的会话只构建最近的几行，并停在最底部', (tester) async {
    final position = await open(tester, _replies('a', 300));
    expect(position.extentAfter, closeTo(0, 1));
    expect(row('a299').hitTestable(), findsOneWidget);
    expect(_CountedText.built.length, lessThan(40));
  });

  testWidgets('打开长回复时分几帧排完，不挤在一帧里', (tester) async {
    await open(tester, const []);
    _CountedText.built.clear();
    events.add([
      for (var i = 0; i < 12; i++)
        _CountedText(id: 'l$i', seq: i, at: _at, text: '很长的回复。' * 200),
    ]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 8));
    final first = _CountedText.built.length;
    expect(first, inInclusiveRange(1, 3));
    await settle(tester);
    expect(_CountedText.built.length, greaterThan(first));
    expect(row('l11').hitTestable(), findsOneWidget);
  });

  testWidgets('一直往上翻能到第一条，补出历史时正在看的内容不动', (tester) async {
    final position = await open(tester, _replies('a', 80));
    for (var i = 0; i < 200 && row('a0').evaluate().isEmpty; i++) {
      position.pointerScroll(-150);
      await tester.pump();
      final before = visibleRow(tester);
      for (var f = 0; f < 3; f++) {
        await tester.pump(const Duration(milliseconds: 16));
        final after = visibleRow(tester);
        expect(after.id, before.id);
        expect(after.top, closeTo(before.top, 1));
      }
    }
    expect(row('a0'), findsOneWidget);
    position.pointerScroll(-position.pixels);
    await settle(tester);
    expect(position.pixels, 0);
    expect(row('a0').hitTestable(), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('在底部时跟随新事件，翻上去以后不被新事件拉走', (tester) async {
    final all = _replies('a', 100);
    final position = await open(tester, all);
    events.add([...all, _reply('a', 100)]);
    await settle(tester);
    expect(row('a100').hitTestable(), findsOneWidget);
    expect(position.extentAfter, closeTo(0, 1));

    position.pointerScroll(-600);
    await settle(tester);
    final before = visibleRow(tester);
    events.add([...all, _reply('a', 100), _reply('a', 101)]);
    await settle(tester);
    final after = visibleRow(tester);
    expect(after.id, before.id);
    expect(after.top, closeTo(before.top, 1));
  });

  testWidgets('翻到最上面再点回到最新，不把中间的内容重新排一遍', (tester) async {
    final position = await open(tester, _replies('a', 300));
    for (var i = 0; i < 600 && row('a0').evaluate().isEmpty; i++) {
      position.pointerScroll(-400);
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(row('a0'), findsOneWidget);
    await settle(tester);
    _CountedText.built.clear();
    await tester.tap(find.byIcon(Icons.arrow_downward_rounded));
    await settle(tester);
    expect(position.extentAfter, closeTo(0, 1));
    expect(row('a299').hitTestable(), findsOneWidget);
    expect(_CountedText.built.length, lessThan(60));
  });

  testWidgets('事件大量减少（收拢、回滚）后仍显示剩下的内容', (tester) async {
    final position = await open(tester, _replies('a', 200));
    events.add(_replies('a', 3));
    await settle(tester);
    expect(row('a2').hitTestable(), findsOneWidget);
    expect(row('a0').hitTestable(), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(position.pixels, 0);
  });

  testWidgets('切换话题后停在新话题的最底部', (tester) async {
    final position = await open(
      tester,
      _replies('a', 200),
      other: _replies('b', 150),
    );
    position.pointerScroll(-900);
    await settle(tester);
    _CountedText.built.clear();
    taskId.value = 'other';
    await settle(tester);
    expect(row('b149').hitTestable(), findsOneWidget);
    expect(position.extentAfter, closeTo(0, 1));
    expect(_CountedText.built.length, lessThan(40));
  });
}
