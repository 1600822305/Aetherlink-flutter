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
    final file = await save();
    await const PluginShareApi().shareFiles([file.path], subject: '性能报告');
  }

  /// 监控发现严重问题时调用。
  void onSevereIssue(PerfIssue issue) {
    if (_autoSave != null) return;
    final last = _lastAutoSave;
    if (last != null && DateTime.now().difference(last) < _kAutoSaveInterval) {
      return;
    }
    _autoSave = Timer(_kAutoSaveDelay, () {
      _autoSave = null;
      if (!PerfMonitor.instance.isRunning) return;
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
    final report = PerfMonitor.instance.report(
      device: await _device(),
      // 自动保存时用户正在操作，不去遍历整个界面。
      scanTree: !auto,
    );
    final dir = await _directory();
    await dir.create(recursive: true);
    final bytes = await compute(_zip, report.toFiles());
    final stamp = report.createdAt
        .toIso8601String()
        .substring(0, 19)
        .replaceAll(RegExp('[-:]'), '')
        .replaceFirst('T', '-');
    final file = File(
      p.join(dir.path, 'aetherlink-perf-$stamp${auto ? '-auto' : ''}.zip'),
    );
    await file.writeAsBytes(bytes, flush: true);
    await _prune(dir);
    return file;
  }

  static Uint8List _zip(Map<String, String> files) {
    final archive = Archive();
    files.forEach((name, text) {
      final bytes = utf8.encode(text);
      archive.addFile(ArchiveFile(name, bytes.length, bytes));
    });
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  static Future<void> _prune(Directory dir) async {
    final files = [
      await for (final e in dir.list())
        if (e is File && e.path.endsWith('.zip')) e,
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
