import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/app/di/app_settings_access.dart';
import 'package:aetherlink_flutter/app/di/model_access.dart';
import 'package:aetherlink_flutter/app/router/app_router.dart';
import 'package:aetherlink_flutter/app/theme/app_theme.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_providers.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message.dart';
import 'package:aetherlink_flutter/features/chat/domain/repositories/chat_repository.dart';
import 'package:aetherlink_flutter/features/chat/presentation/mobile/chat_page/chat_page.dart';
import 'package:aetherlink_flutter/features/settings/presentation/mobile/model_providers/add_provider_page.dart';
import 'package:aetherlink_flutter/shared/domain/model_provider.dart';
import 'package:aetherlink_flutter/features/theming/application/default_theme_spec.dart';
import 'package:aetherlink_flutter/features/welcome/application/onboarding_controller.dart';
import 'package:aetherlink_flutter/features/welcome/presentation/mobile/welcome_page.dart';

/// In-memory KV store standing in for the Drift-backed settings repository:
/// only the two KV methods the onboarding controller touches are implemented.
class _FakeKvStore implements ChatRepository {
  final Map<String, String> values = {};

  @override
  Future<String?> getSetting(String key) async => values[key];

  @override
  Future<void> saveSetting(String key, String value) async {
    values[key] = value;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

void main() {
  testWidgets('Welcome page renders the headline and its three exits', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appModelProvidersProvider.overrideWith((ref) async => const []),
        ],
        child: const MaterialApp(home: WelcomePage()),
      ),
    );

    expect(find.text('AetherLink'), findsOneWidget);
    expect(find.textContaining('接上你的模型'), findsOneWidget);
    expect(find.text('添加模型服务商'), findsOneWidget);
    expect(find.text('我有备份，恢复数据'), findsOneWidget);
    expect(find.text('先跳过'), findsOneWidget);
  });

  /// Pumps the app on the welcome route with the hermetic fakes the chat home
  /// needs (no database): empty chat providers, [providers] as the model store
  /// and the in-memory KV store the onboarding controller hydrates from.
  Future<({ProviderContainer container, _FakeKvStore store})> pumpWelcome(
    WidgetTester tester, {
    List<ModelProvider> providers = const [],
  }) async {
    final store = _FakeKvStore();
    final container = ProviderContainer(
      overrides: [
        currentTopicProvider.overrideWith((ref) => null),
        chatMessagesProvider.overrideWith((ref) => const <Message>[]),
        appSettingsStoreProvider.overrideWithValue(store),
        appModelProvidersProvider.overrideWith((ref) async => providers),
      ],
    );
    addTearDown(container.dispose);
    final router = AppRouter.create(startAtWelcome: true);
    addTearDown(router.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          theme: AppTheme.light(defaultThemeSpec),
          darkTheme: AppTheme.dark(defaultThemeSpec),
          routerConfig: router,
        ),
      ),
    );

    // Precondition: a first-time user lands on the welcome page; the controller
    // hydrates async from the (empty) KV store → still needs onboarding.
    expect(find.text('先跳过'), findsOneWidget);
    final needsOnboarding = await tester.runAsync(
      () => container.read(onboardingControllerProvider.future),
    );
    expect(needsOnboarding, isTrue);
    await tester.pumpAndSettle();
    return (container: container, store: store);
  }

  testWidgets('skipping marks onboarding done and opens the chat home', (
    tester,
  ) async {
    final app = await pumpWelcome(tester);

    await tester.tap(find.text('先跳过'));
    await tester.pumpAndSettle();

    // markStarted() ran: the flag flipped, persisted to the KV store, and we
    // navigated to the chat home.
    expect(app.container.read(onboardingControllerProvider).value, isFalse);
    expect(app.store.values[kFirstTimeUserSettingKey], 'false');
    expect(find.byType(ChatPage), findsOneWidget);
  });

  testWidgets('adding a provider opens the existing page; backing out stays', (
    tester,
  ) async {
    final app = await pumpWelcome(tester);

    await tester.tap(find.text('添加模型服务商'));
    await tester.pumpAndSettle();
    expect(find.byType(AddProviderPage), findsOneWidget);
    expect(find.textContaining('第一步'), findsOneWidget);

    await tester.tap(find.byIcon(LucideIcons.arrowLeft));
    await tester.pumpAndSettle();

    // Nothing was added: still the welcome page, onboarding not marked done.
    expect(find.text('先跳过'), findsOneWidget);
    expect(find.byType(ChatPage), findsNothing);
    expect(app.store.values.containsKey(kFirstTimeUserSettingKey), isFalse);
  });

  testWidgets('backing out of restore without restoring stays on welcome', (
    tester,
  ) async {
    final app = await pumpWelcome(tester);

    await tester.tap(find.text('我有备份，恢复数据'));
    await tester.pumpAndSettle();
    expect(find.text('先跳过'), findsNothing);

    await tester.tap(find.byIcon(LucideIcons.arrowLeft));
    await tester.pumpAndSettle();

    expect(find.text('先跳过'), findsOneWidget);
    expect(find.byType(ChatPage), findsNothing);
    expect(app.store.values.containsKey(kFirstTimeUserSettingKey), isFalse);
  });

  testWidgets('coming back with a keyed provider enters the chat home', (
    tester,
  ) async {
    final app = await pumpWelcome(
      tester,
      providers: const [
        ModelProvider(
          id: 'deepseek',
          name: 'DeepSeek',
          avatar: 'D',
          color: '#754AB4',
          apiKey: 'sk-test',
        ),
      ],
    );

    await tester.tap(find.text('添加模型服务商'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(LucideIcons.arrowLeft));
    await tester.pumpAndSettle();

    expect(app.store.values[kFirstTimeUserSettingKey], 'false');
    expect(find.byType(ChatPage), findsOneWidget);
  });
}
