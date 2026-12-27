import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// [active] 为 true 时把 [child] 画成一张图，之后每帧只移动、缩放这张图；
/// 内容变了才重画，相当于安卓的离屏图层（`setUseCompositingLayer`）。
///
/// Impeller 不缓存图层，外层只要在动，里面的文字每帧都要重新画一遍；带缩放时
/// 字号逐帧变化，字形也没法复用。
class PaintCache extends StatelessWidget {
  const PaintCache({required this.active, required this.child, super.key});

  final ValueListenable<bool> active;
  final Widget child;

  /// [context] 所在的内容此刻是不是用缓存图在显示。装饰性的动画应在这时
  /// 暂停，否则每动一下整张图都要重画。
  static bool isActive(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_PaintCacheScope>()?.active.value ??
      false;

  // 外层边界吸收位移：位移会改到离它最近的图层上，直接落在缓存层会被当成
  // 内容变化而逐帧重画。
  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: _PaintCache(
      active: active,
      child: _PaintCacheScope(active: active, child: child),
    ),
  );
}

class _PaintCacheScope extends InheritedWidget {
  const _PaintCacheScope({required this.active, required super.child});

  final ValueListenable<bool> active;

  // 只在用到时查一次，不订阅。
  @override
  bool updateShouldNotify(_PaintCacheScope oldWidget) => false;
}

class _PaintCache extends SingleChildRenderObjectWidget {
  const _PaintCache({required this.active, super.child});

  final ValueListenable<bool> active;

  @override
  RenderPaintCache createRenderObject(BuildContext context) =>
      RenderPaintCache(active, MediaQuery.devicePixelRatioOf(context));

  @override
  void updateRenderObject(BuildContext context, RenderPaintCache renderObject) {
    renderObject
      ..active = active
      ..devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
  }
}

class RenderPaintCache extends RenderProxyBox {
  RenderPaintCache(this._active, this._devicePixelRatio);

  ValueListenable<bool> _active;
  set active(ValueListenable<bool> value) {
    if (value == _active) return;
    if (attached) {
      _active.removeListener(markNeedsCompositedLayerUpdate);
      value.addListener(markNeedsCompositedLayerUpdate);
    }
    _active = value;
    markNeedsCompositedLayerUpdate();
  }

  double _devicePixelRatio;
  set devicePixelRatio(double value) {
    if (value == _devicePixelRatio) return;
    _devicePixelRatio = value;
    markNeedsCompositedLayerUpdate();
  }

  /// 画成图的累计次数。
  @visibleForTesting
  int get captureCount => (layer as _PaintCacheLayer?)?.captureCount ?? 0;

  @override
  bool get isRepaintBoundary => true;

  @override
  OffsetLayer updateCompositedLayer({
    required covariant OffsetLayer? oldLayer,
  }) =>
      (oldLayer as _PaintCacheLayer? ?? _PaintCacheLayer())
        ..configure(_active.value, size, _devicePixelRatio);

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _active.addListener(markNeedsCompositedLayerUpdate);
    markNeedsCompositedLayerUpdate();
  }

  @override
  void detach() {
    _active.removeListener(markNeedsCompositedLayerUpdate);
    super.detach();
  }
}

class _PaintCacheLayer extends OffsetLayer {
  /// 内容一直在变（正在生成回复）时重画的最短间隔。每帧都重画的话，比不缓存
  /// 还多一次离屏绘制。
  static const Duration _kMinInterval = Duration(milliseconds: 100);

  bool _active = false;
  Size _size = Size.zero;
  double _pixelRatio = 1;

  ui.Picture? _picture;
  Duration _capturedAt = Duration.zero;
  Timer? _refresh;
  int captureCount = 0;

  void configure(bool active, Size size, double pixelRatio) {
    if (active == _active && size == _size && pixelRatio == _pixelRatio) return;
    _active = active;
    _size = size;
    _pixelRatio = pixelRatio;
    _drop();
    markNeedsAddToScene();
  }

  void _drop() {
    _refresh?.cancel();
    _refresh = null;
    _picture?.dispose();
    _picture = null;
  }

  /// 只有自己或后代变了才会被调用；外层移动时引擎直接复用上次的结果。
  @override
  void addToScene(ui.SceneBuilder builder) {
    // 平台视图（网页预览等）画不进图里。
    if (!_active || _size.isEmpty || !supportsRasterization()) {
      _drop();
      super.addToScene(builder);
      return;
    }
    final now = SchedulerBinding.instance.currentSystemFrameTimeStamp;
    final wait = _kMinInterval - (now - _capturedAt);
    if (_picture == null || wait <= Duration.zero) {
      _drop();
      _picture = _capture();
      _capturedAt = now;
    } else {
      // 跳过的后代仍是待更新状态，只要再出一帧就会重新走到这里。
      _refresh ??= Timer(wait, () {
        _refresh = null;
        SchedulerBinding.instance.scheduleFrame();
      });
    }
    engineLayer = builder.pushOffset(
      offset.dx,
      offset.dy,
      oldLayer: engineLayer as ui.OffsetEngineLayer?,
    );
    builder.addPicture(Offset.zero, _picture!);
    builder.pop();
  }

  ui.Picture _capture() {
    captureCount++;
    final builder = ui.SceneBuilder()
      ..pushTransform(
        Matrix4.diagonal3Values(_pixelRatio, _pixelRatio, 1).storage,
      );
    addChildrenToScene(builder);
    final scene = builder.build();
    final pixels = _size * _pixelRatio;
    final image = scene.toImageSync(pixels.width.ceil(), pixels.height.ceil());
    scene.dispose();
    final source =
        Offset.zero & Size(image.width.toDouble(), image.height.toDouble());
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawImageRect(
      image,
      source,
      Offset.zero & source.size / _pixelRatio,
      ui.Paint()..filterQuality = ui.FilterQuality.low,
    );
    image.dispose();
    return recorder.endRecording();
  }

  @override
  void dispose() {
    _drop();
    super.dispose();
  }
}
