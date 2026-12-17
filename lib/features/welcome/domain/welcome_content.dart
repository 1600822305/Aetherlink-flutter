/// Pure-Dart display model for the welcome page: the wordmark, a headline and
/// subtitle, and the label of each of its three exits. Pure data — no Flutter
/// import — so it passes `import_boundaries_test`.
class WelcomeContent {
  const WelcomeContent({
    required this.title,
    required this.headline,
    required this.subtitle,
    required this.connectLabel,
    required this.restoreLabel,
    required this.skipLabel,
  });

  final String title;
  final String headline;
  final String subtitle;
  final String connectLabel;
  final String restoreLabel;
  final String skipLabel;
}
