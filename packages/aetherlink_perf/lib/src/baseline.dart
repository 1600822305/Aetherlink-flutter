import 'frame_collector.dart';
import 'models/perf_context.dart';
import 'models/perf_models.dart';

class _SceneSnapshot {
  const _SceneSnapshot(
    this.frames,
    this.slowPct,
    this.build,
    this.wait,
    this.raster,
  );

  factory _SceneSnapshot.capture(SceneStats s) => _SceneSnapshot(
    s.frames,
    s.slowPct * 100,
    s.build.p95,
    s.rasterWait.p95,
    s.raster.p95,
  );

  factory _SceneSnapshot.parse(Map<String, dynamic> data) {
    double number(String key) {
      final value = data[key];
      if (value is! num || !value.isFinite || value < 0 || value > 1e9) {
        throw const FormatException('基线数值无效');
      }
      return value.toDouble();
    }

    final frames = data['frames'];
    if (frames is! int ||
        frames < 1 ||
        frames > 1000000000 ||
        number('slowPct') > 100) {
      throw const FormatException('基线帧数或慢帧率无效');
    }
    return _SceneSnapshot(
      frames,
      number('slowPct'),
      number('buildP95'),
      number('waitP95'),
      number('rasterP95'),
    );
  }

  final int frames;
  final double slowPct, build, wait, raster;

  Map<String, num> toJson() => {
    'frames': frames,
    'slowPct': slowPct,
    'buildP95': build,
    'waitP95': wait,
    'rasterP95': raster,
  };
}

/// 仅保留比较所需的汇总指标，不持久化 SQL、组件树或逐帧数据。
class PerfBaseline {
  PerfBaseline._(this.createdAt, this.version, this.refreshRate, this._scenes);

  factory PerfBaseline.capture(
    Iterable<SceneStats> scenes, {
    required double refreshRate,
    required String version,
  }) {
    if (!refreshRate.isFinite || refreshRate < 30 || refreshRate > 240) {
      throw const FormatException('刷新率无效');
    }
    final data = <String, _SceneSnapshot>{
      for (final s in scenes)
        if (s.frames > 0 &&
            s.scene.operation?.action != PerfAction.monitorControl &&
            s.scene.operation?.action != PerfAction.monitorDrag)
          s.scene.label: _SceneSnapshot.capture(s),
    };
    if (data.isEmpty) throw const FormatException('请先采集要比较的操作');
    return PerfBaseline._(DateTime.now(), version, refreshRate, data);
  }

  factory PerfBaseline.parse(Object? value) {
    if (value
        case {
          'schema': 1,
          'createdAt': final String time,
          'version': final String version,
          'refreshRate': final num rate,
          'scenes': final Map<String, dynamic> scenes,
        }
        when version.isNotEmpty &&
            version.length <= 96 &&
            !version.contains(RegExp(r'[\r\n]')) &&
            rate >= 30 &&
            rate <= 240 &&
            scenes.isNotEmpty &&
            scenes.length <= 60) {
      final snapshots = <String, _SceneSnapshot>{};
      for (final entry in scenes.entries) {
        if (entry.key.isEmpty || entry.key.length > 256) {
          throw const FormatException('基线场景名称无效');
        }
        if (entry.value case final Map<String, dynamic> row) {
          snapshots[entry.key] = _SceneSnapshot.parse(row);
        } else {
          throw const FormatException('基线场景无效');
        }
      }
      return PerfBaseline._(
        DateTime.parse(time),
        version,
        rate.toDouble(),
        snapshots,
      );
    }
    throw const FormatException('基线格式无效');
  }

  final DateTime createdAt;
  final String version;
  final double refreshRate;
  final Map<String, _SceneSnapshot> _scenes;
  int get sceneCount => _scenes.length;

  Map<String, dynamic> toJson() => {
    'schema': 1,
    'createdAt': createdAt.toIso8601String(),
    'version': version,
    'refreshRate': refreshRate,
    'scenes': {for (final e in _scenes.entries) e.key: e.value.toJson()},
  };

  PerfComparison compare(
    double rate,
    Iterable<SceneStats> scenes, {
    bool hasMixedBudgets = false,
  }) {
    if (hasMixedBudgets) {
      return PerfComparison(this, const [], '本次帧预算发生变化，请在刷新率稳定后重新采集');
    }
    final rows = <PerfDelta>[];
    if ((rate - refreshRate).abs() > 0.5) {
      return PerfComparison(this, rows, '刷新率不一致，暂停对比');
    }
    for (final scene in scenes) {
      final old = _scenes[scene.scene.label];
      if (old == null) continue;
      rows.add(
        PerfDelta._(scene.scene.label, old, _SceneSnapshot.capture(scene)),
      );
    }
    rows.sort((a, b) => b.frames.compareTo(a.frames));
    return PerfComparison(this, rows, rows.isEmpty ? '还没有与基线相同的场景' : null);
  }
}

class PerfDelta {
  PerfDelta._(this.scene, this._old, this._now);
  final String scene;
  final _SceneSnapshot _old, _now;
  int get frames => _now.frames;
  int get baselineFrames => _old.frames;
  bool get isShort => frames < 60 || baselineFrames < 60;
  double get slowDelta => round1(_now.slowPct - _old.slowPct);
  double get buildDelta => round1(_now.build - _old.build);
  double get waitDelta => round1(_now.wait - _old.wait);
  double get rasterDelta => round1(_now.raster - _old.raster);

  String get summary =>
      '慢帧率 ${_signed(slowDelta)} 个百分点，构建 / 等待 / 绘制 P95 '
      '${_signed(buildDelta)} / ${_signed(waitDelta)} / ${_signed(rasterDelta)} ms';
  static String _signed(double v) => v > 0 ? '+$v' : '$v';

  Map<String, dynamic> toJson() => {
    'scene': scene,
    'baseline': _old.toJson(),
    'current': _now.toJson(),
    'shortSample': isShort,
    'slowDeltaPp': slowDelta,
    'buildP95DeltaMs': buildDelta,
    'waitP95DeltaMs': waitDelta,
    'rasterP95DeltaMs': rasterDelta,
  };
}

class PerfComparison {
  const PerfComparison(this.baseline, this.rows, this.note);
  final PerfBaseline baseline;
  final List<PerfDelta> rows;
  final String? note;

  Map<String, dynamic> toJson() => {
    'baselineCreatedAt': baseline.createdAt.toIso8601String(),
    'baselineVersion': baseline.version,
    'baselineRefreshRate': baseline.refreshRate,
    if (note != null) 'note': note,
    'scenes': [for (final row in rows) row.toJson()],
  };
}
