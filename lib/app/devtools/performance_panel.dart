import 'dart:collection';

import 'package:aetherlink_devtools/aetherlink_devtools.dart';
import 'package:aetherlink_perf/aetherlink_perf.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/app/devtools/perf_report_exporter.dart';
import 'package:aetherlink_flutter/features/settings/application/perf_monitor_controller.dart';
import 'package:aetherlink_flutter/shared/widgets/app_toast.dart';

/// The Performance [DevToolsPanel]: detected problems, live gauges and per-page
/// numbers from [PerfMonitor], plus the packaged report.
///
/// This bridge panel lives in `app/` (the composition root) rather than inside
/// the dependency-free `aetherlink_devtools` package, so that package never has
/// to depend on `aetherlink_perf`. It's registered via [DevToolsRegistry] at
/// startup, using the same extension point the Console/Network panels use.
///
/// Ownership of the shared monitor singleton is resolved against the 显示性能监控
/// overlay flag: while the overlay is on it drives collection (the panel only
/// observes); while it's off the panel may start collection on demand and stops
/// it again when disposed (so it never leaks a running monitor).
class PerformancePanel extends DevToolsPanel {
  const PerformancePanel();

  @override
  String get title => '性能';

  @override
  IconData get icon => Icons.speed;

  @override
  Widget build(BuildContext context) => const _PerformanceView();

  /// Feeds the page-level "复制" action: the readable report when collecting.
  @override
  String exportAsText() => PerfMonitor.instance.isRunning
      ? PerfMonitor.instance.report(scanTree: false).toMarkdown()
      : '';
}

class _PerformanceView extends ConsumerStatefulWidget {
  const _PerformanceView();

  @override
  ConsumerState<_PerformanceView> createState() => _PerformanceViewState();
}

class _PerformanceViewState extends ConsumerState<_PerformanceView> {
  final PerfMonitor _monitor = PerfMonitor.instance;

  /// ~60s of history at the monitor's 2 Hz sampling.
  static const int _historyCap = 120;
  final ListQueue<double> _fps = ListQueue<double>();
  final ListQueue<double> _build = ListQueue<double>();
  final ListQueue<double> _wait = ListQueue<double>();
  final ListQueue<double> _raster = ListQueue<double>();

  /// Whether this panel (rather than the overlay) started the monitor — used to
  /// decide whether to stop it on dispose.
  bool _startedByPanel = false;

  /// Last-seen overlay flag, captured in build so [dispose] can read it.
  bool _overlayEnabled = false;

  bool _exporting = false;
  int? _session;

  @override
  void initState() {
    super.initState();
    _monitor.live.addListener(_onLive);
  }

  @override
  void dispose() {
    _monitor.live.removeListener(_onLive);
    // Only tear down collection we ourselves started, and never while the
    // overlay still wants it running.
    if (_startedByPanel && !_overlayEnabled) _monitor.stop();
    super.dispose();
  }

  void _onLive() {
    if (_session != _monitor.session) {
      _clearHistory();
      _session = _monitor.session;
    }
    if (!_monitor.isRunning) return;
    final m = _monitor.live.value;
    _push(_fps, m.fps);
    _push(_build, m.buildMs);
    _push(_raster, m.rasterMs);
    _push(_wait, m.rasterWaitMs);
    if (mounted) setState(() {});
  }

  void _push(ListQueue<double> q, double v) {
    q.add(v);
    while (q.length > _historyCap) {
      q.removeFirst();
    }
  }

  void _clearHistory() {
    _fps.clear();
    _build.clear();
    _raster.clear();
    _wait.clear();
  }

  void _start() {
    PerfReportExporter.instance.start();
    _startedByPanel = true;
    setState(() {});
  }

  void _stop() {
    _monitor.stop();
    _startedByPanel = false;
    setState(_clearHistory);
  }

  void _restart() {
    _monitor.clear();
    setState(_clearHistory);
  }

  Future<void> _export() async {
    setState(() => _exporting = true);
    try {
      await PerfReportExporter.instance.exportAndShare();
    } catch (e) {
      if (mounted) AppToast.error(context, '打包失败：$e');
    }
    if (mounted) setState(() => _exporting = false);
  }

  @override
  Widget build(BuildContext context) {
    _overlayEnabled = ref.watch(perfMonitorControllerProvider);

    if (!_monitor.isRunning) return _StoppedHint(onStart: _start);

    return _monitor.measure(PerfWork.panel, () => _dashboard(context));
  }

  Widget _dashboard(BuildContext context) {
    _monitor.mark(PerfMarker.panelBuild);
    final issues = _monitor.issues.value;
    return ListView(
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 20),
      children: [
        _actions(),
        const SizedBox(height: 10),
        _Card(
          title: issues.isEmpty ? '暂未发现问题' : '发现 ${issues.length} 个问题',
          child: issues.isEmpty
              ? Text(
                  '回到要检查的页面正常使用一会儿，再回来看结果。',
                  style: Theme.of(context).textTheme.bodySmall,
                )
              : Column(
                  children: [
                    for (final i in issues.take(20)) _IssueTile(issue: i),
                    if (issues.length > 20)
                      const Text('仅显示前 20 项，完整问题列表见导出报告。'),
                  ],
                ),
        ),
        const SizedBox(height: 10),
        _liveCard(),
        const SizedBox(height: 10),
        _scenesCard(),
        const SizedBox(height: 10),
        _comparisonCard(),
        const SizedBox(height: 10),
        _probesCard(),
        const SizedBox(height: 10),
        _overheadCard(),
      ],
    );
  }

  Widget _actions() {
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        FilledButton.icon(
          onPressed: _exporting ? null : _export,
          icon: const Icon(Icons.ios_share, size: 18),
          label: Text(_exporting ? '打包中…' : '打包并分享报告'),
        ),
        OutlinedButton(
          onPressed: _exporting ? null : _restart,
          child: const Text('重新采集'),
        ),
        if (!_overlayEnabled)
          OutlinedButton(
            onPressed: _exporting ? null : _stop,
            child: const Text('停止'),
          ),
      ],
    );
  }

  Widget _liveCard() {
    final m = _monitor.live.value;
    final budget = _monitor.budgetMs;
    return _Card(
      title: '实时（近 ${_fps.length ~/ 2} 秒）',
      child: Column(
        children: [
          _SparkRow(
            label: m.idle ? '静止' : '帧率',
            values: _fps.toList(growable: false),
            color: const Color(0xFF66BB6A),
            // Higher is better; scale to the refresh rate.
            maxHint: 1000 / budget,
          ),
          const SizedBox(height: 10),
          _SparkRow(
            label: '构建 ms',
            values: _build.toList(growable: false),
            color: const Color(0xFF42A5F5),
            budget: budget,
          ),
          const SizedBox(height: 10),
          _SparkRow(
            label: '等待 ms',
            values: _wait.toList(growable: false),
            color: const Color(0xFF9775CF),
            budget: budget,
          ),
          const SizedBox(height: 10),
          _SparkRow(
            label: '绘制 ms',
            values: _raster.toList(growable: false),
            color: const Color(0xFFFFB74D),
            budget: budget,
          ),
          const SizedBox(height: 10),
          const Text('等待指构建结束到绘制开始的间隔，单独统计。', style: TextStyle(fontSize: 12)),
          if (m.scene != null)
            Text(
              '最近帧 · ${m.scene}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          _line(
            '屏幕刷新率',
            '${_monitor.refreshRate.round()} Hz，'
                '每帧 ${budget.toStringAsFixed(1)} 毫秒',
          ),
          _line('慢帧', '${(m.slowPct * 100).toStringAsFixed(1)}%'),
          _line(
            '内存',
            '${m.rssMb.round()} MB，'
                '其中图片缓存 ${m.imageCacheMb.round()} MB',
          ),
        ],
      ),
    );
  }

  Widget _scenesCard() {
    final scenes = _monitor.scenes.toList()
      ..sort((a, b) => b.frames.compareTo(a.frames));
    return _Card(
      title: '各场景表现',
      child: Column(
        children: [
          for (final s in scenes.take(12))
            _line(
              s.scene.label,
              '${s.fps == 0 ? '—' : '${s.fps.round()} 帧'}'
              ' · 慢 ${(s.slowPct * 100).toStringAsFixed(1)}%',
            ),
        ],
      ),
    );
  }

  Widget _comparisonCard() {
    final result = _monitor.comparison;
    final style = Theme.of(context).textTheme.bodySmall;
    return _Card(
      title: '与基线对比',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_monitor.hasMixedBudgets && result == null)
            Text('帧预算发生变化，请在刷新率稳定后重新采集', style: style),
          Text('保存本机分场景汇总，重新采集相同操作。差值为本次减基线，任一侧不足 60 帧会标为小样本。', style: style),
          PerfBaselineControls(
            onChanged: PerfReportExporter.instance.updateBaseline,
          ),
          if (result != null) ...[
            if (result.note != null) Text(result.note!, style: style),
            for (final row in result.rows.take(12))
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  '${row.scene} · ${row.baselineFrames} → ${row.frames} 帧${row.isShort ? '（小样本）' : ''}\n${row.summary}',
                  style: style,
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _probesCard() {
    final scenes = _monitor.scenes.where((s) => s.markers.isNotEmpty).toList()
      ..sort((a, b) => b.slowFrames.compareTo(a.slowFrames));
    return _Card(
      title: '组件、动画与缓存',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '只统计已接入的组件。构建含首次挂载，关联帧不代表因果。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          for (final s in scenes.take(12))
            ExpansionTile(
              key: PageStorageKey('perf-probes-${s.scene.label}'),
              dense: true,
              tilePadding: EdgeInsets.zero,
              title: Text(
                s.scene.label,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              subtitle: Text(
                '等待超预算 ${s.waitFrames} 帧 · 最长连续慢帧 ${s.longestSlowRun} 帧',
              ),
              children: [
                for (final e in s.markers.entries)
                  _line(
                    e.key.label,
                    '${e.value.count} 次 · 同帧慢 ${e.value.slowFrames}/${e.value.frames}',
                  ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _overheadCard() => _Card(
    title: '监控自身开销',
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('采集端同步耗时，部分操作会重叠。', style: Theme.of(context).textTheme.bodySmall),
        for (final e in _monitor.overhead.entries)
          _line(
            e.key.label,
            '${e.value['count']} 次 · 峰值 ${e.value['maxUs']} μs',
          ),
      ],
    ),
  );

  Widget _line(String label, String value) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: theme.textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}

class _IssueTile extends StatelessWidget {
  const _IssueTile({required this.issue});

  final PerfIssue issue;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final secondary = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final color = switch (issue.severity) {
      PerfSeverity.critical || PerfSeverity.high => theme.colorScheme.error,
      PerfSeverity.medium => const Color(0xFFFB8C00),
      PerfSeverity.low => theme.colorScheme.onSurfaceVariant,
    };
    return Theme(
      data: theme.copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        key: ValueKey(issue.key),
        dense: true,
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: 8),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        title: Text(issue.title, style: theme.textTheme.bodyMedium),
        subtitle: Text(
          issue.count > 1
              ? '${issue.severity.label} · ${issue.count} 次'
              : issue.severity.label,
          style: theme.textTheme.bodySmall?.copyWith(color: color),
        ),
        children: [
          for (final e in issue.evidence)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: SelectableText(e, style: secondary),
            ),
          Text('往哪查：${issue.advice}', style: theme.textTheme.bodySmall),
        ],
      ),
    );
  }
}

/// A labeled sparkline: current value chip + a hand-drawn line chart (no chart
/// dependency). [budget] draws a dashed reference line; [maxHint] sets a minimum
/// y-axis ceiling so a flat-but-good series isn't amplified into noise.
class _SparkRow extends StatelessWidget {
  const _SparkRow({
    required this.label,
    required this.values,
    required this.color,
    this.budget,
    this.maxHint,
  });

  final String label;
  final List<double> values;
  final Color color;
  final double? budget;
  final double? maxHint;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final last = values.isEmpty ? 0.0 : values.last;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SizedBox(
          width: 52,
          child: Text(label, style: theme.textTheme.bodySmall),
        ),
        Expanded(
          child: SizedBox(
            height: 40,
            child: CustomPaint(
              painter: _SparkPainter(
                values: values,
                color: color,
                budget: budget,
                maxHint: maxHint,
                gridColor: theme.dividerColor,
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: 44,
          child: Text(
            last.toStringAsFixed(budget == null ? 0 : 1),
            textAlign: TextAlign.right,
            style: theme.textTheme.bodySmall?.copyWith(
              fontFamily: 'monospace',
              color: color,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    );
  }
}

class _SparkPainter extends CustomPainter {
  _SparkPainter({
    required this.values,
    required this.color,
    required this.gridColor,
    this.budget,
    this.maxHint,
  });

  final List<double> values;
  final Color color;
  final Color gridColor;
  final double? budget;
  final double? maxHint;

  @override
  void paint(Canvas canvas, Size size) {
    final baseline = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    canvas.drawLine(
      Offset(0, size.height - 0.5),
      Offset(size.width, size.height - 0.5),
      baseline,
    );

    if (values.length < 2) return;

    var maxV = maxHint ?? 0;
    for (final v in values) {
      if (v > maxV) maxV = v;
    }
    if (budget != null && budget! > maxV) maxV = budget!;
    if (maxV <= 0) maxV = 1;

    double x(int i) => size.width * i / (values.length - 1);
    double y(double v) => size.height - (v / maxV).clamp(0, 1) * size.height;

    // Optional budget reference line (dashed).
    if (budget != null) {
      final by = y(budget!);
      final dash = Paint()
        ..color = gridColor
        ..strokeWidth = 1;
      for (double dx = 0; dx < size.width; dx += 6) {
        canvas.drawLine(Offset(dx, by), Offset(dx + 3, by), dash);
      }
    }

    final path = Path()..moveTo(x(0), y(values[0]));
    for (var i = 1; i < values.length; i++) {
      path.lineTo(x(i), y(values[i]));
    }

    // Faint fill under the line.
    final fill = Path.from(path)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(fill, Paint()..color = color.withValues(alpha: 0.12));

    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_SparkPainter old) =>
      old.values != values || old.color != color || old.budget != budget;
}

class _Card extends StatelessWidget {
  const _Card({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: theme.dividerColor),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              title,
              style: theme.textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.w600,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 6),
            child,
          ],
        ),
      ),
    );
  }
}

class _StoppedHint extends StatelessWidget {
  const _StoppedHint({required this.onStart});

  final VoidCallback onStart;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.speed,
            size: 40,
            color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.4),
          ),
          const SizedBox(height: 8),
          Text(
            '性能监控未在采集',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: Text(
              '与「外观→开发者工具→显示性能监控」浮窗共用同一采集器',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: onStart,
            icon: const Icon(Icons.play_arrow_rounded, size: 20),
            label: const Text('开始采集'),
          ),
        ],
      ),
    );
  }
}
