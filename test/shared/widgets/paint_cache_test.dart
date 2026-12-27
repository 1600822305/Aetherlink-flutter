import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/shared/widgets/paint_cache.dart';
import 'package:aetherlink_flutter/shared/widgets/sidebar_host.dart';

void main() {
  List<RenderPaintCache> caches(WidgetTester tester) =>
      tester.allRenderObjects.whereType<RenderPaintCache>().toSet().toList();

  group('缓存层', () {
    late ValueNotifier<bool> active;
    late ValueNotifier<double> dx;
    late ValueNotifier<double> scale;
    late ValueNotifier<Color> color;
    final screen = GlobalKey();

    setUp(() {
      active = ValueNotifier(false);
      dx = ValueNotifier(0);
      scale = ValueNotifier(1);
      color = ValueNotifier(Colors.red);
    });

    Future<void> pump(WidgetTester tester) async {
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(200, 200);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          home: RepaintBoundary(
            key: screen,
            child: ListenableBuilder(
              listenable: Listenable.merge([dx, scale]),
              builder: (_, child) => Transform.translate(
                offset: Offset(dx.value, 0),
                child: Transform.scale(scale: scale.value, child: child),
              ),
              child: PaintCache(
                active: active,
                child: ColoredBox(
                  color: Colors.white,
                  // 列表项各有自己的重绘边界，和真实消息列表一样。
                  child: ListView(
                    children: [
                      for (var i = 0; i < 4; i++)
                        ValueListenableBuilder(
                          valueListenable: color,
                          builder: (_, value, _) => Container(
                            height: 15,
                            margin: const EdgeInsets.all(5),
                            color: i == 1 ? value : Colors.blue,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    Future<Uint8List> pixels(WidgetTester tester) async {
      final data = await tester.runAsync(() async {
        final image =
            await (screen.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary)
                .toImage(pixelRatio: 2);
        final bytes = await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        image.dispose();
        return bytes!.buffer.asUint8List();
      });
      return data!;
    }

    testWidgets('画面和不缓存时逐像素一致', (tester) async {
      await pump(tester);
      dx.value = 20;
      await tester.pump();
      final plain = await pixels(tester);
      active.value = true;
      await tester.pump();
      expect(caches(tester).single.captureCount, 1);
      expect(await pixels(tester), plain);
    });

    testWidgets('只移动、缩放时不重画', (tester) async {
      await pump(tester);
      active.value = true;
      await tester.pump();
      for (var i = 1; i <= 30; i++) {
        dx.value = i * 2.0;
        scale.value = 1 - i / 600;
        await tester.pump(const Duration(milliseconds: 8));
      }
      expect(caches(tester).single.captureCount, 1);
    });

    testWidgets('只平移（缩放恒为 1）时也不重画', (tester) async {
      await pump(tester);
      active.value = true;
      await tester.pump();
      for (var i = 1; i <= 30; i++) {
        dx.value = i * 2.0;
        await tester.pump(const Duration(milliseconds: 8));
      }
      expect(caches(tester).single.captureCount, 1);
    });

    testWidgets('内容变了会更新，连续变化时限制次数，最后一次不会漏', (tester) async {
      await pump(tester);
      active.value = true;
      await tester.pump();
      for (var i = 0; i < 50; i++) {
        color.value = Color(0xFF000000 + i * 5);
        await tester.pump(const Duration(milliseconds: 8));
      }
      expect(
        caches(tester).single.captureCount,
        allOf(greaterThan(2), lessThan(6)),
      );
      color.value = Colors.green;
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump(const Duration(milliseconds: 60));
      await tester.pump(const Duration(milliseconds: 60));
      final cached = await pixels(tester);
      active.value = false;
      await tester.pump();
      expect(cached, await pixels(tester));
    });

    testWidgets('停用后恢复正常绘制，不留定时器', (tester) async {
      await pump(tester);
      active.value = true;
      await tester.pump();
      color.value = Colors.green;
      await tester.pump(const Duration(milliseconds: 5));
      active.value = false;
      await tester.pump();
      final count = caches(tester).single.captureCount;
      color.value = Colors.orange;
      await tester.pump();
      expect(caches(tester).single.captureCount, count);
    });
  });

  for (final mode in SidebarDisplayMode.values) {
    testWidgets('${mode.name}：只有悬浮模式缓存，拖动时两层各只画一次', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(400, 800);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: SidebarHost(
            displayMode: mode,
            drawer: const Center(child: Text('drawer')),
            child: const Scaffold(body: Center(child: Text('content'))),
          ),
        ),
      );
      final gesture = await tester.startGesture(const Offset(5, 400));
      for (var i = 0; i < 25; i++) {
        await gesture.moveBy(const Offset(8, 0));
        await tester.pump(const Duration(milliseconds: 8));
      }
      final expected = mode == SidebarDisplayMode.floating ? 1 : 0;
      expect(caches(tester).map((c) => c.captureCount), everyElement(expected));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(
        SidebarScope.of(tester.element(find.text('content'))).isSidebarOpen,
        isTrue,
      );
      for (final cache in caches(tester)) {
        expect(cache.captureCount, lessThanOrEqualTo(2));
      }
    });
  }

  testWidgets('键盘还没收完时不缓存', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const MaterialApp(
        home: SidebarHost(
          displayMode: SidebarDisplayMode.floating,
          drawer: Text('drawer'),
          child: Scaffold(body: Text('content')),
        ),
      ),
    );
    final gesture = await tester.startGesture(const Offset(5, 400));
    for (var i = 0; i < 6; i++) {
      await gesture.moveBy(const Offset(12, 0));
      await tester.pump(const Duration(milliseconds: 8));
    }
    expect(caches(tester).map((c) => c.captureCount), everyElement(0));
    tester.view.viewInsets = FakeViewPadding.zero;
    await gesture.moveBy(const Offset(12, 0));
    await tester.pump(const Duration(milliseconds: 8));
    expect(caches(tester).map((c) => c.captureCount), everyElement(1));
    await gesture.up();
    await tester.pumpAndSettle();
  });
}
