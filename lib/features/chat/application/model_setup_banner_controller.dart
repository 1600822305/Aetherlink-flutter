import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'model_setup_banner_controller.g.dart';

/// Whether the user closed the 还没配置模型 banner on the chat page.
///
/// Held for the app session only: kept alive so leaving and re-entering the
/// chat page does not bring the banner back, but a new launch reminds again
/// until a model is connected.
@Riverpod(keepAlive: true)
class ModelSetupBannerDismissed extends _$ModelSetupBannerDismissed {
  @override
  bool build() => false;

  void dismiss() => state = true;
}
