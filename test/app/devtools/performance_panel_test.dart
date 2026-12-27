import 'package:aetherlink_perf/aetherlink_perf.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/app/devtools/performance_panel.dart';
import 'package:aetherlink_flutter/core/database/app_database.dart';
import 'package:aetherlink_flutter/core/database/database_provider.dart';

void main() {
  testWidgets('列出发现的问题，展开能看到依据和建议', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 850);
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final monitor = PerfMonitor.instance
      ..start()
      ..setRoute('/chat');
    await tester.runAsync(() async {
      for (var i = 0; i < 260; i++) {
        await monitor.traceQuery(
          'SELECT * FROM message_block_rows WHERE message_id = ?',
          () async => 1,
        );
      }
    });
    monitor.report(scanTree: false);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(useMaterial3: false),
          builder: (_, child) => PerfOverlayHost(
            enabled: true,
            onExport: () async {},
            child: child!,
          ),
          home: Scaffold(
            appBar: AppBar(title: const Text('开发者工具')),
            body: Builder(builder: const PerformancePanel().build),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 600));

    await tester.tap(find.textContaining('同一条查询').first);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('一次批量查'), findsOneWidget);
    monitor.stop();
    await tester.pumpWidget(const SizedBox());
  });
}
