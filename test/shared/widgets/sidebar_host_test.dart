import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/shared/widgets/sidebar_host.dart';

void main() {
  void setViewport(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
  }

  Widget buildHarness({
    double width = 350,
    SidebarDisplayMode displayMode = SidebarDisplayMode.overlay,
    bool dockedCollapsed = false,
    ValueChanged<bool>? onDockedCollapsedChanged,
    ValueChanged<double>? onWidthPreview,
    ValueChanged<double>? onWidthCommit,
    VoidCallback? onOpened,
  }) {
    return MaterialApp(
      home: SidebarHost(
        width: width,
        displayMode: displayMode,
        dockedCollapsed: dockedCollapsed,
        onDockedCollapsedChanged: onDockedCollapsedChanged,
        onWidthPreview: onWidthPreview,
        onWidthCommit: onWidthCommit,
        onOpened: onOpened,
        drawer: Builder(
          builder: (context) {
            final scope = SidebarScope.watch(context)!;
            return Container(
              key: const ValueKey('sidebar'),
              color: Colors.blueGrey,
              child: Column(
                children: [
                  Text(
                    'drawer:${scope.isDocked}:${scope.isSidebarOpen}',
                    key: const ValueKey('sidebar-status'),
                  ),
                  TextButton(
                    key: const ValueKey('close-if-drawer'),
                    onPressed: () => SidebarScope.of(context).closeIfDrawer(),
                    child: const Text('closeIfDrawer'),
                  ),
                ],
              ),
            );
          },
        ),
        child: Builder(
          builder: (context) {
            final scope = SidebarScope.watch(context)!;
            return Scaffold(
              key: const ValueKey('main-scaffold'),
              body: Column(
                children: [
                  Text(
                    'main:${scope.isDocked}:${scope.isSidebarOpen}',
                    key: const ValueKey('main-status'),
                  ),
                  TextButton(
                    key: const ValueKey('toggle-btn'),
                    onPressed: () => SidebarScope.of(context).toggleSidebar(),
                    child: const Text('toggle'),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  test('safeMaxSidebarWidth respects narrow and wide breakpoints', () {
    expect(isWideSidebarLayout(899), isFalse);
    expect(isWideSidebarLayout(900), isTrue);

    expect(safeMaxSidebarWidth(360), 312);
    expect(safeMaxSidebarWidth(500), kSidebarMobileMax);
    expect(safeMaxSidebarWidth(900), 900 - kSidebarViewportSafeMargin);
    expect(safeMaxSidebarWidth(1600), kSidebarWidthMax);
  });

  testWidgets('收起的侧栏等页面出来后才构建，提前打开则立刻补上', (tester) async {
    setViewport(tester, const Size(400, 800));
    final sidebar = find.byKey(const ValueKey('sidebar'), skipOffstage: false);

    await tester.pumpWidget(buildHarness());
    expect(sidebar, findsNothing);
    await tester.pump(const Duration(milliseconds: 500));
    expect(sidebar, findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(buildHarness());
    await tester.tap(find.byKey(const ValueKey('toggle-btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(sidebar, findsOneWidget);
    await tester.pumpAndSettle();
  });

  testWidgets('wide viewport defaults to docked side-by-side split layout', (
    tester,
  ) async {
    setViewport(tester, const Size(1200, 800));
    await tester.pumpWidget(buildHarness());

    expect(find.text('main:true:true'), findsOneWidget);
    expect(find.text('drawer:true:true'), findsOneWidget);

    final sidebarRect = tester.getRect(find.byKey(const ValueKey('sidebar')));
    final mainRect = tester.getRect(
      find.byKey(const ValueKey('main-scaffold')),
    );

    expect(sidebarRect.left, 0);
    expect(sidebarRect.width, 350);
    // 1px divider sits between sidebar and main content.
    expect(mainRect.left, 351);
    expect(mainRect.width, 1200 - 351);
  });

  testWidgets('wide viewport toggles collapse/expand and notifies callback', (
    tester,
  ) async {
    setViewport(tester, const Size(1200, 800));
    final collapsedEvents = <bool>[];
    var collapsed = false;

    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) => buildHarness(
          dockedCollapsed: collapsed,
          onDockedCollapsedChanged: (v) {
            collapsedEvents.add(v);
            setState(() => collapsed = v);
          },
        ),
      ),
    );

    // closeIfDrawer must be a no-op in docked mode.
    await tester.tap(find.byKey(const ValueKey('close-if-drawer')));
    await tester.pumpAndSettle();
    expect(collapsedEvents, isEmpty);
    expect(find.text('main:true:true'), findsOneWidget);

    // Toggle collapses the docked sidebar and expands main content to full width.
    await tester.tap(find.byKey(const ValueKey('toggle-btn')));
    await tester.pumpAndSettle();
    expect(collapsedEvents, [true]);
    expect(find.text('main:true:false'), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const ValueKey('main-scaffold'))).width,
      1200,
    );

    // Toggle expands it back.
    await tester.tap(find.byKey(const ValueKey('toggle-btn')));
    await tester.pumpAndSettle();
    expect(collapsedEvents, [true, false]);
    expect(find.text('main:true:true'), findsOneWidget);
    expect(
      tester.getRect(find.byKey(const ValueKey('main-scaffold'))).left,
      351,
    );
  });

  testWidgets('wide viewport honors persisted dockedCollapsed on first build', (
    tester,
  ) async {
    setViewport(tester, const Size(1200, 800));
    await tester.pumpWidget(buildHarness(dockedCollapsed: true));

    expect(find.text('main:true:false'), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const ValueKey('main-scaffold'))).width,
      1200,
    );
  });

  testWidgets('wide viewport supports dragging divider to resize sidebar', (
    tester,
  ) async {
    setViewport(tester, const Size(1200, 800));
    double width = 350;
    double? committed;

    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) => buildHarness(
          width: width,
          onWidthCommit: (w) => setState(() {
            width = w;
            committed = w;
          }),
        ),
      ),
    );

    // Drag the divider at x = 350 to the right by 100px; width updates locally
    // during drag and commits once on release.
    final gesture = await tester.startGesture(const Offset(350, 400));
    await gesture.moveBy(const Offset(100, 0));
    await tester.pump();
    expect(committed, isNull);
    expect(
      tester.getRect(find.byKey(const ValueKey('main-scaffold'))).left,
      closeTo(451, 1),
    );

    await gesture.up();
    await tester.pump();

    expect(width, closeTo(450, 1));
    expect(committed, closeTo(450, 1));
    expect(
      tester.getRect(find.byKey(const ValueKey('main-scaffold'))).left,
      closeTo(451, 1),
    );
  });

  testWidgets('narrow viewport uses drawer mode and closeIfDrawer closes it', (
    tester,
  ) async {
    setViewport(tester, const Size(400, 800));
    var openCount = 0;

    await tester.pumpWidget(buildHarness(onOpened: () => openCount++));

    expect(find.text('main:false:false'), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const ValueKey('main-scaffold'))).width,
      400,
    );

    await tester.tap(find.byKey(const ValueKey('toggle-btn')));
    await tester.pumpAndSettle();
    expect(find.text('main:false:true'), findsOneWidget);
    expect(openCount, 1);

    await tester.tap(find.byKey(const ValueKey('close-if-drawer')));
    await tester.pumpAndSettle();
    expect(find.text('main:false:false'), findsOneWidget);
  });

  testWidgets(
    'resizing across breakpoint switches cleanly between docked and drawer',
    (tester) async {
      setViewport(tester, const Size(1200, 800));
      await tester.pumpWidget(buildHarness());
      expect(find.text('main:true:true'), findsOneWidget);

      // Shrink to narrow mobile width: switches to closed drawer.
      tester.view.physicalSize = const Size(420, 800);
      await tester.pump();
      expect(find.text('main:false:false'), findsOneWidget);

      // Grow back to desktop width: restores docked open state.
      tester.view.physicalSize = const Size(1100, 800);
      await tester.pump();
      expect(find.text('main:true:true'), findsOneWidget);
    },
  );
}
