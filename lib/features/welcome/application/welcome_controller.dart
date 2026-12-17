import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'package:aetherlink_flutter/features/welcome/domain/welcome_content.dart';

part 'welcome_controller.g.dart';

/// Supplies the welcome page with its display text from the application layer
/// (the page stays a pure view — no business logic, see PROJECT_STRUCTURE).
///
/// Strings are static, as the original `welcome.*` i18n namespace was. A real
/// i18n system is a separate later effort and is intentionally not built here;
/// when it lands only this provider changes, not the view.
@riverpod
WelcomeContent welcomeContent(Ref ref) => const WelcomeContent(
  title: 'AetherLink',
  headline: '接上你的模型，\n就能开始聊',
  subtitle: '用你自己的 API Key，选哪家模型由你决定。',
  connectLabel: '添加模型服务商',
  restoreLabel: '我有备份，恢复数据',
  skipLabel: '先跳过',
);
