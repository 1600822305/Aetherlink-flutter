import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/shared/services/windows_desktop.dart';

final windowsDesktopSettingsControllerProvider =
    AsyncNotifierProvider.autoDispose<
      WindowsDesktopSettingsController,
      WindowsDesktopSettings
    >(WindowsDesktopSettingsController.new);

class WindowsDesktopSettingsController
    extends AsyncNotifier<WindowsDesktopSettings> {
  bool _isSaving = false;

  @override
  Future<WindowsDesktopSettings> build() => WindowsDesktop.readSettings();

  Future<void> setCloseToTray(bool enabled) =>
      _save(() => WindowsDesktop.setCloseToTray(enabled));

  Future<void> setLaunchAtLogin(bool enabled) =>
      _save(() => WindowsDesktop.setLaunchAtLogin(enabled));

  Future<void> _save(Future<WindowsDesktopSettings> Function() update) async {
    if (_isSaving) return;
    _isSaving = true;
    final next = await AsyncValue.guard(update);
    _isSaving = false;
    if (ref.mounted) state = next;
  }
}
