import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:aetherlink_flutter/app/di/model_access.dart';
import 'package:aetherlink_flutter/app/router/app_router.dart';
import 'package:aetherlink_flutter/features/chat/presentation/mobile/chat_page/message_list_states.dart';
import 'package:aetherlink_flutter/features/chat/presentation/mobile/chat_page/model_setup_banner.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/chat_input_bar/chat_input_bar.dart';
import 'package:aetherlink_flutter/features/models/domain/current_model.dart';
import 'package:aetherlink_flutter/shared/domain/model.dart';
import 'package:aetherlink_flutter/shared/domain/model_provider.dart';

const _connected = CurrentModel(
  provider: ModelProvider(
    id: 'deepseek',
    name: 'DeepSeek',
    avatar: 'D',
    color: '#754AB4',
  ),
  model: Model(
    id: 'deepseek-chat',
    name: 'deepseek-chat',
    provider: 'DeepSeek',
  ),
);

void main() {
  Future<void> pumpBanner(WidgetTester tester, CurrentModel? current) async {
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const Scaffold(body: ModelSetupBanner()),
        ),
        GoRoute(
          path: AppRouter.defaultModelPath,
          builder: (_, _) => const Scaffold(body: Text('model settings')),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appCurrentModelProvider.overrideWith((ref) async => current),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('ModelSetupBanner', () {
    testWidgets('shows without a current model and opens the setup flow', (
      tester,
    ) async {
      await pumpBanner(tester, null);

      expect(find.text('还没配置模型'), findsOneWidget);
      await tester.tap(find.text('去配置'));
      await tester.pumpAndSettle();

      expect(find.text('model settings'), findsOneWidget);
    });

    testWidgets('is hidden once a model is connected', (tester) async {
      await pumpBanner(tester, _connected);

      expect(find.text('还没配置模型'), findsNothing);
    });

    testWidgets('closing it hides it', (tester) async {
      await pumpBanner(tester, null);

      await tester.tap(find.byTooltip('关闭提示'));
      await tester.pumpAndSettle();

      expect(find.text('还没配置模型'), findsNothing);
    });
  });

  group('ChatEmptyState starter prompts', () {
    testWidgets('keeps the notice and lists the prompts', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: ChatEmptyState())),
      );

      expect(find.text('对话开始了，请输入您的问题'), findsOneWidget);
      expect(find.textContaining('MCP'), findsOneWidget);
    });

    testWidgets('tapping a prompt hands its text to the composer, unsent', (
      tester,
    ) async {
      final inserted = <String>[];
      ChatInputBar.registerInsertTextHook(inserted.add);
      addTearDown(() => ChatInputBar.unregisterInsertTextHook(inserted.add));
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: ChatEmptyState())),
      );

      await tester.tap(find.textContaining('MCP'));

      expect(inserted, ['用三句话解释什么是 MCP，并举一个生活里的例子。']);
    });

    testWidgets('is not hidden behind the composer on a short screen', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 420);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: ChatEmptyState(bottomReserve: 120)),
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.textContaining('MCP'), findsOneWidget);
    });
  });
}
