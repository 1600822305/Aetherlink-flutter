import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/app/router/app_router.dart';
import 'package:aetherlink_flutter/features/settings/application/llm_auto_retry_controller.dart';
import 'package:aetherlink_flutter/features/settings/application/windows_desktop_settings_controller.dart';
import 'package:aetherlink_flutter/features/settings/presentation/widgets/model_settings_widgets.dart';

class WindowsDesktopSettingsPage extends ConsumerWidget {
  const WindowsDesktopSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(windowsDesktopSettingsControllerProvider);
    final controller = ref.read(
      windowsDesktopSettingsControllerProvider.notifier,
    );
    return Scaffold(
      appBar: ModelSettingsAppBar(
        title: '桌面与后台',
        onBack: () => context.canPop()
            ? context.pop()
            : context.go(AppRouter.settingsPath),
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              const ModelSectionTitle('窗口与启动'),
              const SizedBox(height: 10),
              ModelSettingsCard(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: settings.when(
                  loading: () => const LinearProgressIndicator(),
                  error: (error, _) => ListTile(
                    title: Text(
                      error is PlatformException && error.message != null
                          ? error.message!
                          : '无法读取桌面设置',
                    ),
                    trailing: TextButton(
                      onPressed: () => ref.invalidate(
                        windowsDesktopSettingsControllerProvider,
                      ),
                      child: const Text('重新读取'),
                    ),
                  ),
                  data: (value) => Column(
                    children: [
                      SwitchListTile(
                        secondary: const Icon(LucideIcons.panelTop, size: 20),
                        title: const Text('关闭窗口时最小化到托盘'),
                        subtitle: Text(
                          value.closeToTray
                              ? '聊天和智能体继续运行。右键点击托盘图标可退出。'
                              : '关闭窗口将退出应用。任务运行时会先询问。',
                        ),
                        value: value.closeToTray,
                        onChanged: controller.setCloseToTray,
                      ),
                      const Divider(height: 1),
                      SwitchListTile(
                        secondary: const Icon(LucideIcons.power, size: 20),
                        title: const Text('开机自启动'),
                        subtitle: const Text('登录 Windows 后自动打开 AetherLink'),
                        value: value.launchAtLogin,
                        onChanged: controller.setLaunchAtLogin,
                      ),
                    ],
                  ),
                ),
              ),
              const Padding(
                padding: EdgeInsets.fromLTRB(4, 10, 4, 22),
                child: Text('再次打开时会恢复窗口大小、位置和最大化状态。应用已运行时，重复启动会唤回原窗口。'),
              ),
              const ModelSectionTitle('后台执行'),
              const SizedBox(height: 10),
              ModelSettingsCard(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: SwitchListTile(
                  secondary: const Icon(LucideIcons.refreshCw, size: 20),
                  title: const Text('聊天请求失败自动重试'),
                  subtitle: const Text('尚未收到回复时，网络错误或服务繁忙会自动重试，最多 3 次。'),
                  value: ref.watch(chatLlmAutoRetryProvider),
                  onChanged: ref.read(chatLlmAutoRetryProvider.notifier).set,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
