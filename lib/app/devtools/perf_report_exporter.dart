import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:aetherlink_perf/aetherlink_perf.dart';
import 'package:archive/archive.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:aetherlink_flutter/core/platform/impl/share_impl.dart';

/// 把性能报告打成 zip：手动导出时调起系统分享，发现严重问题时自动存一份。
///
/// 安卓上存在应用的外部目录（`Android/data/<包名>/files/perf_reports`），连着
/// 电脑时可以直接用 adb 取，不必先分享出来。
class PerfReportExporter {
  PerfReportExporter({Future<Directory> Function()? directory})
    : _directory = directory ?? _defaultDirectory;

  static final PerfReportExporter instance = PerfReportExporter();

  /// 只留最近几份，免得越攒越多。
  static const int _kMaxReports = 10;

  /// 严重问题往往接连出现，隔一阵再存，让一份报告里能多收集一些。
  static const Duration _kAutoSaveDelay = Duration(seconds: 15);
  static const Duration _kAutoSaveInterval = Duration(minutes: 3);

  final Future<Directory> Function() _directory;
  Timer? _autoSave;
  int? _autoSession;
  static const int _kMaxBaselineBytes = 128 * 1024;
  Future<void>? _restoring;
  bool _exporting = false;
  bool _savingBaseline = false;
  bool _baselineLoaded = false;

  void start() {
    PerfMonitor.instance
      ..onSevereIssue = onSevereIssue
      ..start();
    if (!_baselineLoaded) unawaited(_restoreBaseline());
  }

  Future<File> _baselineFile() async {
    final directory = await _directory();
    final mode = kReleaseMode
        ? 'release'
        : kProfileMode
        ? 'profile'
        : 'debug';
    return File(p.join(directory.path, 'baseline-$mode.json'));
  }

  Future<void> _restoreBaseline() {
    if (_baselineLoaded) return Future.value();
    return _restoring ??= _readBaseline().whenComplete(() => _restoring = null);
  }

  Future<void> _readBaseline() async {
    try {
      final file = await _baselineFile();
      if (await file.exists() && await file.length() <= _kMaxBaselineBytes) {
        final data = await file
            .openRead(0, _kMaxBaselineBytes)
            .transform(utf8.decoder)
            .join();
        PerfMonitor.instance.baseline = PerfBaseline.parse(jsonDecode(data));
      }
      _baselineLoaded = true;
    } on FormatException {
      _baselineLoaded = true;
      debugPrint('性能基线格式无效，已跳过');
    } on Object catch (e) {
      debugPrint('无法恢复性能基线（${e.runtimeType}）');
    }
  }

  Future<void> updateBaseline(bool save) async {
    if (_savingBaseline) throw StateError('正在更新基线');
    _savingBaseline = true;
    try {
      final monitor = PerfMonitor.instance;
      final session = monitor.session;
      if (save) await monitor.waitForTimings();
      await _restoreBaseline();
      final file = await _baselineFile();
      if (save) {
        final device = await _device();
        if (!monitor.isRunning || session != monitor.session) {
          throw StateError('采集已结束或重置');
        }
        if (monitor.hasMixedBudgets) {
          throw const FormatException('帧预算变化，请在刷新率稳定后重新采集');
        }
        final snapshot = PerfBaseline.capture(
          monitor.scenes,
          refreshRate: monitor.refreshRate,
          version: device['应用版本']?.toString() ?? '未知版本',
        );
        await file.parent.create(recursive: true);
        final temp = File('${file.path}.tmp');
        final bytes = utf8.encode(jsonEncode(snapshot.toJson()));
        if (bytes.length > _kMaxBaselineBytes) throw StateError('基线过大');
        try {
          await temp.writeAsBytes(bytes, flush: true);
          if (session != monitor.session) throw StateError('采集已结束或重置');
          await temp.rename(file.path);
        } finally {
          if (await temp.exists()) await temp.delete();
        }
        monitor.baseline = snapshot;
      } else {
        if (await file.exists()) await file.delete();
        monitor.baseline = null;
      }
      _baselineLoaded = true;
    } finally {
      _savingBaseline = false;
    }
  }

  DateTime? _lastAutoSave;

  static Future<Directory> _defaultDirectory() async {
    final base = Platform.isAndroid
        ? await getExternalStorageDirectory()
        : null;
    return Directory(
      p.join(
        (base ?? await getApplicationSupportDirectory()).path,
        'perf_reports',
      ),
    );
  }

  /// 打包当前报告并调起系统分享。
  Future<void> exportAndShare() async {
    final session = PerfMonitor.instance.session;
    final file = await save();
    if (session != PerfMonitor.instance.session) throw StateError('采集已结束或重置');
    await const PluginShareApi().shareFiles([file.path], subject: '性能报告');
  }

  /// 监控发现严重问题时调用。
  void onSevereIssue(PerfIssue issue) {
    final session = PerfMonitor.instance.session;
    if (_autoSave != null && _autoSession == session) return;
    _autoSave?.cancel();
    _autoSave = null;
    _autoSession = session;
    final last = _lastAutoSave;
    if (last != null && DateTime.now().difference(last) < _kAutoSaveInterval) {
      return;
    }
    _autoSave = Timer(_kAutoSaveDelay, () {
      _autoSave = null;
      if (!PerfMonitor.instance.isRunning ||
          PerfMonitor.instance.session != session) {
        return;
      }
      _lastAutoSave = DateTime.now();
      unawaited(
        save(auto: true).then<void>(
          (_) {},
          onError: (Object e) => debugPrint('自动保存性能报告失败：$e'),
        ),
      );
    });
  }

  Future<File> save({bool auto = false}) async {
    if (_exporting) throw StateError('报告正在生成');
    _exporting = true;
    try {
      return await _save(auto);
    } finally {
      _exporting = false;
    }
  }

  Future<File> _save(bool auto) async {
    final monitor = PerfMonitor.instance;
    final session = monitor.session;
    if (!auto) await monitor.waitForTimings();
    await _restoreBaseline();
    final device = await _device();
    if (!monitor.isRunning || session != monitor.session) {
      throw StateError('采集已结束或重置');
    }
    final report = monitor.report(
      device: device,
      // 自动保存时用户正在操作，不去遍历整个界面。
      scanTree: !auto,
    );
    // 只传独立快照，避免 isolate 捕获宿主、计时器或数据库连接。
    final bytes = await compute(_zip, report);
    if (session != monitor.session) throw StateError('采集已结束或重置');
    final dir = await _directory();
    await dir.create(recursive: true);
    final stamp = report.createdAt
        .toIso8601String()
        .substring(0, 19)
        .replaceAll(RegExp('[-:]'), '')
        .replaceFirst('T', '-');
    final file = File(
      p.join(dir.path, 'aetherlink-perf-$stamp${auto ? '-auto' : ''}.zip'),
    );
    final temp = File('${file.path}.tmp');
    try {
      await temp.writeAsBytes(bytes, flush: true);
      if (session != monitor.session) throw StateError('采集已结束或重置');
      await temp.rename(file.path);
    } finally {
      if (await temp.exists()) await temp.delete();
    }
    await _prune(dir);
    return file;
  }

  static Uint8List _zip(PerfReport report) {
    final files = report.toFiles();
    final archive = Archive();
    files.forEach((name, text) {
      final bytes = utf8.encode(text);
      archive.addFile(ArchiveFile(name, bytes.length, bytes));
    });
    return ZipEncoder().encodeBytes(archive);
  }

  static Future<void> _prune(Directory dir) async {
    final files = [
      await for (final e in dir.list(followLinks: false))
        if (e is File &&
            p.basename(e.path).startsWith('aetherlink-perf-') &&
            e.path.endsWith('.zip'))
          e,
    ]..sort((a, b) => b.path.compareTo(a.path));
    for (final old in files.skip(_kMaxReports)) {
      try {
        await old.delete();
      } on FileSystemException {
        // 正在被分享的文件删不掉，下次再清。
      }
    }
  }

  static Future<Map<String, Object?>> _device() async {
    final info = <String, Object?>{};
    try {
      final app = await PackageInfo.fromPlatform();
      info['应用版本'] = '${app.version} (${app.buildNumber})';
    } catch (_) {}
    info['构建模式'] = kReleaseMode
        ? 'release'
        : kProfileMode
        ? 'profile（比正式版略慢）'
        : 'debug（比正式版慢很多，数据仅供参考）';
    try {
      final data = (await DeviceInfoPlugin().deviceInfo).data;
      final model = [data['manufacturer'], data['model']].nonNulls.join(' ');
      if (model.isNotEmpty) info['设备'] = model;
      final version = data['version'];
      if (version is Map && version['release'] != null) {
        info['安卓版本'] = '${version['release']} (SDK ${version['sdkInt']})';
      }
    } catch (_) {}
    info['系统'] = Platform.operatingSystemVersion;
    info['处理器核数'] = Platform.numberOfProcessors;
    return info;
  }
}
