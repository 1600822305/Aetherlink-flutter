import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/app/di/agent_browser_access.dart';
import 'package:aetherlink_flutter/features/agent/application/agent_providers.dart';
import 'package:aetherlink_flutter/features/agent/application/timeline_view.dart';
import 'package:aetherlink_flutter/features/agent/presentation/mobile/agent_task_shell.dart';
import 'package:aetherlink_flutter/shared/widgets/page_swipe_lock.dart';
import 'package:aetherlink_flutter/shared/widgets/sidebar_host.dart';

Future<SidebarController> _openTask(
  WidgetTester tester, {
  SidebarDisplayMode mode = SidebarDisplayMode.floating,
  PreferredSizeWidget? topBar,
  double width = 400,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 800);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        agentTaskProvider('task').overrideWithValue(null),
        agentTimelineProvider(
          'task',
        ).overrideWithValue(AgentTimelineView.empty),
        agentBrowserHandoffsProvider.overrideWithBuild(
          (ref, notifier) => const [],
        ),
      ],
      child: MaterialApp(
        home: SidebarHost(
          hasScopedDragRegion: true,
          displayMode: mode,
          drawer: const ColoredBox(color: Colors.blue),
          child: Scaffold(
            body: AgentTaskShell(taskId: 'task', topBar: topBar),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return SidebarScope.of(tester.element(find.byType(AgentTaskShell)));
}

PageController _pager(WidgetTester tester) =>
    tester.widget<PageView>(find.byType(PageView)).controller!;

void main() {
  testWidgets('推开模式支持从事件流中间右滑，反向拖回后不误翻页', (tester) async {
    final sidebar = await _openTask(tester, mode: SidebarDisplayMode.push);
    final gesture = await tester.startGesture(const Offset(80, 300));
    await gesture.moveBy(const Offset(230, 0));
    await tester.pump();
    expect(sidebar.isSidebarOpen, isTrue);
    await gesture.moveBy(const Offset(-215, 0));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(sidebar.isSidebarOpen, isFalse);
    expect(_pager(tester).page, 0);
    await tester.dragFrom(const Offset(80, 300), const Offset(260, 0));
    await tester.pumpAndSettle();
    expect(sidebar.isSidebarOpen, isTrue);
  });

  testWidgets('覆盖模式仍从左边缘打开，工作台边缘右滑只返回事件流', (tester) async {
    final sidebar = await _openTask(tester, mode: SidebarDisplayMode.overlay);
    await tester.dragFrom(const Offset(80, 300), const Offset(260, 0));
    await tester.pumpAndSettle();
    expect(sidebar.isSidebarOpen, isFalse);
    final pager = _pager(tester);
    pager.jumpToPage(1);
    await tester.pumpAndSettle();
    await tester.dragFrom(const Offset(10, 300), const Offset(300, 0));
    await tester.pumpAndSettle();
    expect(pager.page, 0);
    expect(sidebar.isSidebarOpen, isFalse);
    await tester.dragFrom(const Offset(10, 300), const Offset(300, 0));
    await tester.pumpAndSettle();
    expect(sidebar.isSidebarOpen, isTrue);
  });

  testWidgets('横向滚动内容优先，竖滑和取消不拉出侧栏', (tester) async {
    final code = ScrollController(initialScrollOffset: 420);
    addTearDown(code.dispose);
    final sidebar = await _openTask(
      tester,
      topBar: PreferredSize(
        preferredSize: const Size.fromHeight(80),
        child: SingleChildScrollView(
          controller: code,
          scrollDirection: Axis.horizontal,
          child: const SizedBox(width: 1200, height: 80),
        ),
      ),
    );
    await tester.dragFrom(const Offset(50, 35), const Offset(270, 0));
    await tester.pumpAndSettle();
    expect(code.offset, lessThan(200));
    expect(sidebar.isSidebarOpen, isFalse);
    await tester.dragFrom(const Offset(60, 300), const Offset(12, 250));
    await tester.pumpAndSettle();
    expect(sidebar.isSidebarOpen, isFalse);
    final gesture = await tester.startGesture(const Offset(100, 300));
    await gesture.moveBy(const Offset(75, 0));
    await tester.pump();
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.byType(AgentTaskShell)).dx, 0);
    expect(_pager(tester).page, 0);
  });

  testWidgets('宽屏折叠侧栏不响应任务页右滑', (tester) async {
    final sidebar = await _openTask(tester, width: 1200);
    expect(sidebar.isDocked, isTrue);
    sidebar.closeSidebar();
    await tester.pumpAndSettle();
    await tester.dragFrom(const Offset(150, 300), const Offset(380, 0));
    await tester.pumpAndSettle();
    expect(sidebar.isSidebarOpen, isFalse);
  });

  testWidgets('事件流右滑跟手拉出悬浮侧栏，左滑进入工作台，右滑只返回事件流', (tester) async {
    final sidebar = await _openTask(tester);
    final pager = _pager(tester);
    final gesture = await tester.startGesture(const Offset(100, 300));
    await gesture.moveBy(const Offset(90, 0));
    await tester.pump();
    expect(
      tester.getTopLeft(find.byType(AgentTaskShell)).dx,
      inInclusiveRange(80, 110),
    );
    await gesture.moveBy(const Offset(130, 0));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(sidebar.isSidebarOpen, isTrue);
    expect(pager.page, 0);
    await tester.dragFrom(const Offset(360, 300), const Offset(-280, 0));
    await tester.pumpAndSettle();
    expect(sidebar.isSidebarOpen, isFalse);
    await tester.dragFrom(const Offset(350, 300), const Offset(-300, 0));
    await tester.pumpAndSettle();
    expect(pager.page, 1);
    expect(sidebar.isSidebarOpen, isFalse);
    await tester.dragFrom(const Offset(65, 300), const Offset(310, 0));
    await tester.pumpAndSettle();
    expect(pager.page, 0);
    expect(sidebar.isSidebarOpen, isFalse);
  });

  testWidgets('工作台终端选区锁阻止翻页和侧栏，解锁后可以返回', (tester) async {
    final sidebar = await _openTask(tester);
    final pager = _pager(tester);
    pager.jumpToPage(1);
    await tester.pumpAndSettle();
    final lock = tester
        .widget<PageSwipeLockScope>(find.byType(PageSwipeLockScope))
        .lock;
    final holder = Object();
    lock.acquire(holder);
    await tester.pump();
    await tester.dragFrom(const Offset(65, 300), const Offset(300, 0));
    await tester.pumpAndSettle();
    expect(sidebar.isSidebarOpen, isFalse);
    expect(pager.page, 1);
    lock.release(holder);
    await tester.pump();
    await tester.dragFrom(const Offset(65, 300), const Offset(300, 0));
    await tester.pumpAndSettle();
    expect(pager.page, 0);
  });
}
