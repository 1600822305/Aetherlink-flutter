import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/app/di/model_access.dart';
import 'package:aetherlink_flutter/app/router/app_router.dart';
import 'package:aetherlink_flutter/features/chat/application/model_setup_banner_controller.dart';

/// A one-line prompt under the top bar while no chat model is connected, with a
/// shortcut into the first-run setup. Hidden once a current model exists, while
/// that is still loading, and after the user closes it.
class ModelSetupBanner extends ConsumerWidget {
  const ModelSetupBanner({super.key});

  static const String _message = '还没配置模型';
  static const String _connectLabel = '去配置';
  static const String _closeTooltip = '关闭提示';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = ref.watch(appCurrentModelProvider);
    final dismissed = ref.watch(modelSetupBannerDismissedProvider);
    if (dismissed || !current.hasValue || current.value != null) {
      return const SizedBox.shrink();
    }

    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: theme.dividerColor)),
      ),
      child: Padding(
        padding: const EdgeInsets.only(left: 16, right: 4),
        child: Row(
          children: [
            Text(
              _message,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.textTheme.bodySmall?.color,
              ),
            ),
            TextButton(
              onPressed: () => context.push(AppRouter.defaultModelPath),
              child: const Text(_connectLabel),
            ),
            const Spacer(),
            IconButton(
              tooltip: _closeTooltip,
              icon: const Icon(LucideIcons.x, size: 18),
              onPressed: () => ref
                  .read(modelSetupBannerDismissedProvider.notifier)
                  .dismiss(),
            ),
          ],
        ),
      ),
    );
  }
}
