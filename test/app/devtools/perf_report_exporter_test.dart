import 'dart:convert';
import 'dart:io';

import 'package:aetherlink_perf/aetherlink_perf.dart';
import 'package:archive/archive.dart';
import 'package:drift/drift.dart' show ApplyInterceptor;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:aetherlink_flutter/app/devtools/perf_report_exporter.dart';
import 'package:aetherlink_flutter/core/database/app_database.dart';
import 'package:aetherlink_flutter/core/database/app_settings_dao.dart';
import 'package:aetherlink_flutter/core/database/perf_query_interceptor.dart';

void main() {
  final monitor = PerfMonitor.instance;
  late Directory dir;
  late PerfReportExporter exporter;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('perf_report');
    exporter = PerfReportExporter(directory: () async => dir);
  });
  tearDown(() {
    monitor.stop();
    dir.deleteSync(recursive: true);
  });

  Map<String, String> unzip(File file) => {
    for (final f in ZipDecoder().decodeBytes(file.readAsBytesSync()))
      f.name: utf8.decode(f.content as List<int>),
  };

  testWidgets('数据库语句会进报告，参数不会；停用后不再记录', (tester) async {
    await tester.runAsync(() async {
      final db = AppDatabase(
        NativeDatabase.memory().interceptWith(PerfQueryInterceptor()),
      );
      addTearDown(db.close);
      final settings = AppSettingDao(db);
      await db.customSelect('SELECT 1').get();
      monitor.start();
      const secret = '这句话不该出现在报告里';
      for (var i = 0; i < 3; i++) {
        await settings.setValue('k$i', secret);
        await settings.getValue('k$i');
      }
      final files = unzip(await exporter.save());
      expect(files.keys, ['report.md', 'report.json', 'frames.csv']);
      expect(files.values.join(), isNot(contains(secret)));
      final report = jsonDecode(files['report.json']!) as Map<String, dynamic>;
      final frequent =
          (report['queries'] as Map<String, dynamic>)['mostFrequent'] as List;
      expect(
        frequent.map((q) => (q as Map<String, dynamic>)['count']),
        contains(3),
      );
      expect((report['tree'] as Map<String, dynamic>)['elements'], isPositive);

      await expectLater(
        db.customSelect('SELECT * FROM no_such_table').get(),
        throwsA(anything),
      );
      monitor.stop();
      await settings.getValue('k0');
      expect(monitor.report(scanTree: false).queries, isEmpty);
    });
  });

  testWidgets('只保留最近 10 份', (tester) async {
    await tester.runAsync(() async {
      for (var i = 10; i < 30; i++) {
        File(
          p.join(dir.path, 'aetherlink-perf-202601$i-000000.zip'),
        ).writeAsStringSync('旧');
      }
      monitor.start();
      final latest = await exporter.save(auto: true);
      final left = dir.listSync().map((e) => p.basename(e.path)).toList();
      expect(left, hasLength(10));
      expect(left, contains(p.basename(latest.path)));
      expect(latest.path, endsWith('-auto.zip'));
    });
  });

  testWidgets('悬浮窗：展开看问题，点一下打包，拖动时算在触摸场景里', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.reset);
    var exported = 0;
    monitor
      ..start()
      ..setRoute('/chat');
    await tester.pumpWidget(
      MaterialApp(
        builder: (_, child) => PerfOverlayHost(
          enabled: true,
          onExport: () async => exported++,
          child: child!,
        ),
        home: const Scaffold(),
      ),
    );
    expect(find.text('—'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.speed));
    await tester.pump();
    expect(find.text('暂未发现问题'), findsOneWidget);
    await tester.tap(find.text('打包并分享报告'));
    await tester.pump();
    expect(exported, 1);
    expect(find.text('已打包'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));

    final gesture = await tester.startGesture(const Offset(200, 700));
    expect(monitor.context.touching, isTrue);
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 600));
    expect(monitor.context.touching, isFalse);
    await tester.tap(find.byIcon(Icons.speed));
    await tester.pump();
    monitor.stop();
  });
}
