import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/core/database/app_database.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_providers.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/dialogs/system_prompt_dialog.dart';
import 'package:aetherlink_flutter/shared/domain/assistant.dart';
import 'package:aetherlink_flutter/shared/domain/topic.dart';

void main() {
  testWidgets('组合预览能滑到底，但不能编辑', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWith((ref) => db),
          debugChatSeedProvider.overrideWith((ref) async {}),
        ],
        child: MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showSystemPromptDialog(
                context,
                assistant: Assistant(
                  id: 'a',
                  name: '助手',
                  systemPrompt: [
                    for (var i = 0; i < 80; i++) '助手规则第 $i 行',
                  ].join('\n'),
                ),
                topic: Topic(
                  id: 't',
                  assistantId: 'a',
                  name: '话题',
                  createdAt: DateTime(2026),
                  updatedAt: DateTime(2026),
                  prompt: '话题追加规则',
                ),
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('组合预览'));
    await tester.pumpAndSettle();

    final field = find.byType(EditableText);
    final text = tester.widget<EditableText>(field).controller.text;
    expect(text, contains('助手规则第 79 行'));
    expect(text, contains('话题追加规则'));
    final position = tester
        .state<ScrollableState>(
          find.descendant(of: field, matching: find.byType(Scrollable)),
        )
        .position;
    expect(position.maxScrollExtent, greaterThan(0));
    for (var i = 0; i < 20; i++) {
      await tester.drag(field, const Offset(0, -200), warnIfMissed: false);
      await tester.pumpAndSettle();
    }
    expect(position.pixels, position.maxScrollExtent);

    await tester.tap(field, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
    expect(tester.widget<EditableText>(field).readOnly, isTrue);
  });
}
