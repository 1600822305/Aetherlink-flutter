import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:aetherlink_flutter/app/di/model_access.dart';
import 'package:aetherlink_flutter/app/router/app_router.dart';
import 'package:aetherlink_flutter/features/welcome/application/onboarding_controller.dart';
import 'package:aetherlink_flutter/features/welcome/application/welcome_controller.dart';

/// The first-run welcome page: what AetherLink needs (a model) and three ways
/// out — add a provider, restore a backup, or skip.
///
/// A pure view over the existing pages: adding a provider opens 添加提供商 and
/// restoring opens 备份与恢复, both pushed on top so back returns here. Only
/// leaving for good marks onboarding done (so this page never returns): skipping
/// does, and so does coming back from either page with a provider that has a
/// key — the add or the restore actually happened. Backing out empty-handed
/// leaves the user on this page. Every color is a theme token.
class WelcomePage extends ConsumerWidget {
  const WelcomePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final content = ref.watch(welcomeContentProvider);
    final theme = Theme.of(context);

    void enterChat() {
      ref.read(onboardingControllerProvider.notifier).markStarted();
      context.go(AppRouter.chatPath);
    }

    Future<void> open(String path) async {
      final router = GoRouter.of(context);
      await router.push<void>(path);
      final providers = await ref.read(appModelProvidersProvider.future);
      final configured = providers.any(
        (provider) => provider.apiKey?.isNotEmpty ?? false,
      );
      if (configured && context.mounted) enterChat();
    }

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 500),
            child: CustomScrollView(
              slivers: [
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const SizedBox(height: 8),
                        Text(
                          content.title,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const Spacer(),
                        Text(
                          content.headline,
                          style: theme.textTheme.headlineMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          content.subtitle,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.textTheme.bodySmall?.color,
                          ),
                        ),
                        const Spacer(),
                        FilledButton(
                          onPressed: () => open(AppRouter.addProviderPath),
                          child: Text(content.connectLabel),
                        ),
                        const SizedBox(height: 8),
                        OutlinedButton(
                          onPressed: () => open(AppRouter.backupSettingsPath),
                          child: Text(content.restoreLabel),
                        ),
                        const SizedBox(height: 4),
                        TextButton(
                          onPressed: enterChat,
                          child: Text(content.skipLabel),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
