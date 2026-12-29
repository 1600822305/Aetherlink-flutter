import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'models/perf_models.dart';

/// An image decoded much larger than it is shown.
typedef OversizedImage = ({
  int width,
  int height,
  int shownWidth,
  int shownHeight,
  double mb,
});

/// What is mounted right now, including pages underneath the current one and
/// list rows kept alive off screen.
class TreeScan {
  const TreeScan({
    required this.elements,
    required this.types,
    required this.oversizedImages,
    required this.tookMs,
  });

  /// Element count; every one costs memory and takes part in layout.
  final int elements;

  /// The most common widget types, with their counts.
  final List<({String type, int count})> types;
  final List<OversizedImage> oversizedImages;
  final double tookMs;

  static const int _limit = 200000;

  /// Walks the whole tree, so only call it when nothing is animating.
  static TreeScan? capture() {
    final root = WidgetsBinding.instance.rootElement;
    if (root == null) return null;
    final watch = Stopwatch()..start();
    final counts = <Type, int>{};
    final images = <OversizedImage>[];
    final stack = <Element>[root];
    var elements = 0;
    while (stack.isNotEmpty && elements < _limit) {
      final element = stack.removeLast();
      elements++;
      counts.update(
        element.widget.runtimeType,
        (n) => n + 1,
        ifAbsent: () => 1,
      );
      if (element is RenderObjectElement) {
        final render = element.renderObject;
        if (render is RenderImage) {
          final image = _oversized(render, element);
          if (image != null) {
            images.add(image);
            if (images.length == 40) {
              images.sort((a, b) => b.mb.compareTo(a.mb));
              images.length = 20;
            }
          }
        }
      }
      element.visitChildren((child) {
        if (stack.length + elements < _limit) stack.add(child);
      });
    }
    final top = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    images.sort((a, b) => b.mb.compareTo(a.mb));
    return TreeScan(
      elements: elements,
      types: [for (final e in top.take(40)) (type: '${e.key}', count: e.value)],
      oversizedImages: images.take(20).toList(),
      tookMs: watch.elapsedMicroseconds / 1000,
    );
  }

  static OversizedImage? _oversized(RenderImage render, Element element) {
    final image = render.image;
    if (image == null || !render.hasSize || render.size.isEmpty) return null;
    final mb = image.width * image.height * 4 / (1024 * 1024);
    if (mb < 8) return null;
    // 扫描不能给业务 Element 注册额外的 InheritedWidget 依赖。
    final ratio =
        element.findAncestorWidgetOfExactType<View>()?.view.devicePixelRatio ??
        1;
    final shown = render.size * ratio;
    if (image.width * image.height < shown.width * shown.height * 4) {
      return null;
    }
    return (
      width: image.width,
      height: image.height,
      shownWidth: shown.width.round(),
      shownHeight: shown.height.round(),
      mb: mb,
    );
  }

  Map<String, dynamic> toJson() => {
    'elements': elements,
    'types': {for (final t in types) t.type: t.count},
    'oversizedImages': [
      for (final i in oversizedImages)
        {
          'decoded': '${i.width}x${i.height}',
          'shown': '${i.shownWidth}x${i.shownHeight}',
          'mb': round1(i.mb),
        },
    ],
    'scanMs': round1(tookMs),
  };
}
