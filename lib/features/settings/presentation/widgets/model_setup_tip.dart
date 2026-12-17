import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/app/di/model_access.dart';

/// A short how-to line for the model-provider pages, shown only while no chat
/// model is selected — i.e. to someone still setting up — and gone for everyone
/// else. Theme tokens only.
class ModelSetupTip extends ConsumerWidget {
  const ModelSetupTip(this.message, {super.key});

  final String message;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = ref.watch(appCurrentModelProvider);
    if (!current.hasValue || current.value != null) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: theme.colorScheme.primary.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                LucideIcons.info,
                size: 16,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: 8),
              Expanded(child: Text(message, style: theme.textTheme.bodySmall)),
            ],
          ),
        ),
      ),
    );
  }
}
