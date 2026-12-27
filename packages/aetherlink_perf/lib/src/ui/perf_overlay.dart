import 'package:flutter/material.dart';

import '../models/perf_models.dart';
import '../perf_monitor.dart';

/// Packages the current report and hands it to the user.
typedef PerfExportCallback = Future<void> Function();

/// Wraps [child] with the draggable performance overlay when [enabled].
///
/// Drop this in `MaterialApp.builder` so the panel floats above every route.
/// When disabled it returns [child] untouched (zero overhead).
class PerfOverlayHost extends StatelessWidget {
  const PerfOverlayHost({
    super.key,
    required this.child,
    required this.enabled,
    this.onExport,
  });

  final Widget child;
  final bool enabled;
  final PerfExportCallback? onExport;

  @override
  Widget build(BuildContext context) {
    if (!enabled) return child;
    return Stack(
      textDirection: TextDirection.ltr,
      fit: StackFit.expand,
      children: [
        child,
        PerfOverlay(onExport: onExport),
      ],
    );
  }
}

const Color _good = Color(0xFF66BB6A);
const Color _warn = Color(0xFFFFB74D);
const Color _bad = Color(0xFFE57373);

Color _severityColor(PerfSeverity s) => switch (s) {
  PerfSeverity.critical || PerfSeverity.high => _bad,
  PerfSeverity.medium => _warn,
  PerfSeverity.low => Colors.white54,
};

/// The floating, draggable performance panel. Collapsed it shows the frame rate
/// and how many problems were found; expanded it lists them and exports.
class PerfOverlay extends StatefulWidget {
  const PerfOverlay({super.key, this.onExport});

  final PerfExportCallback? onExport;

  @override
  State<PerfOverlay> createState() => _PerfOverlayState();
}

class _PerfOverlayState extends State<PerfOverlay> {
  // Remembered for the session so the panel keeps its spot across rebuilds.
  static Offset _position = const Offset(12, 80);
  static bool _expanded = false;

  final PerfMonitor _monitor = PerfMonitor.instance;
  bool _exporting = false;

  /// Shown on the export button for a moment after it finishes. The overlay
  /// sits above the navigator, so it has no toast to use.
  String? _exportResult;

  Future<void> _export() async {
    setState(() => _exporting = true);
    String result;
    try {
      await widget.onExport!();
      result = '已打包';
    } catch (_) {
      result = '打包失败，请重试';
    }
    if (!mounted) return;
    setState(() {
      _exporting = false;
      _exportResult = result;
    });
    await Future<void>.delayed(const Duration(seconds: 2));
    if (mounted) setState(() => _exportResult = null);
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final maxX = media.size.width - 56;
    final maxY = media.size.height - 56;
    final left = _position.dx.clamp(0.0, maxX > 0 ? maxX : 0.0);
    final top = _position.dy.clamp(media.padding.top, maxY > 0 ? maxY : 0.0);

    return Positioned(
      left: left,
      top: top,
      child: ListenableBuilder(
        listenable: Listenable.merge([_monitor.live, _monitor.issues]),
        builder: (context, _) {
          final m = _monitor.live.value;
          final issues = _monitor.issues.value;
          // NOTE: deliberately NOT using BackdropFilter here. On Android's
          // Impeller backend (release builds) a BackdropFilter could leave the
          // whole panel unpainted; a plain opaque card renders reliably.
          return Material(
            type: MaterialType.transparency,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(_expanded ? 12 : 10),
              child: Container(
                width: _expanded ? 272 : null,
                decoration: BoxDecoration(
                  color: const Color(0xFF1E1E1E),
                  borderRadius: BorderRadius.circular(_expanded ? 12 : 10),
                  border: Border.all(color: const Color(0x1AFFFFFF)),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  // The collapsed panel gets an unbounded width, where stretch
                  // would throw.
                  crossAxisAlignment: _expanded
                      ? CrossAxisAlignment.stretch
                      : CrossAxisAlignment.start,
                  children: [
                    _titleBar(m, issues),
                    if (_expanded) _body(m, issues),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _titleBar(PerfLiveMetrics m, List<PerfIssue> issues) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanUpdate: (d) => setState(() => _position += d.delta),
      onTap: () => setState(() => _expanded = !_expanded),
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: _expanded ? 12 : 9,
          vertical: _expanded ? 10 : 6,
        ),
        color: const Color(0x1FFFFFFF),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.speed, size: _expanded ? 18 : 14, color: Colors.white),
            SizedBox(width: _expanded ? 8 : 6),
            if (_expanded) ...[
              const Expanded(
                child: Text(
                  '性能监控',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const Icon(Icons.expand_less, size: 18, color: Colors.white),
            ] else ...[
              Text(
                m.fps > 0 ? m.fps.toStringAsFixed(0) : '—',
                style: TextStyle(
                  color: _fpsColor(m),
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                ),
              ),
              if (issues.isNotEmpty) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 5),
                  decoration: BoxDecoration(
                    color: _severityColor(issues.first.severity),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '${issues.length}',
                    style: const TextStyle(
                      color: Colors.black,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _body(PerfLiveMetrics m, List<PerfIssue> issues) {
    final budget = _monitor.budgetMs;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _row(
            '帧率',
            m.fps > 0
                ? '${m.fps.toStringAsFixed(0)}${m.idle ? ' · 静止' : ''}'
                : '—',
            _fpsColor(m),
          ),
          _row(
            '构建',
            '${m.buildMs.toStringAsFixed(1)} ms',
            _costColor(m.buildMs, budget),
          ),
          _row(
            '绘制',
            '${m.rasterMs.toStringAsFixed(1)} ms',
            _costColor(m.rasterMs, budget),
          ),
          _row(
            '慢帧',
            '${(m.slowPct * 100).toStringAsFixed(1)}%',
            m.slowPct < 0.02
                ? _good
                : m.slowPct < 0.1
                ? _warn
                : _bad,
          ),
          _row('内存', '${m.rssMb.toStringAsFixed(0)} MB', Colors.white70),
          const SizedBox(height: 8),
          Text(
            issues.isEmpty ? '暂未发现问题' : '发现 ${issues.length} 个问题',
            style: const TextStyle(color: Colors.white70, fontSize: 12),
          ),
          for (final issue in issues.take(3))
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 5, right: 6),
                    child: Icon(
                      Icons.circle,
                      size: 7,
                      color: _severityColor(issue.severity),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      issue.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 10),
          Row(
            children: [
              if (widget.onExport != null) ...[
                Expanded(
                  child: _button(
                    _exporting ? '打包中…' : _exportResult ?? '打包并分享报告',
                    _exporting ? null : _export,
                  ),
                ),
                const SizedBox(width: 8),
              ],
              _button('重新采集', _monitor.clear),
            ],
          ),
        ],
      ),
    );
  }

  Widget _row(String label, String value, Color color) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: const TextStyle(color: Colors.white, fontSize: 12.5),
            ),
          ),
          Text(
            value,
            style: TextStyle(
              color: color,
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }

  Widget _button(String label, VoidCallback? onPressed) => TextButton(
    style: TextButton.styleFrom(
      backgroundColor: const Color(0x29FFFFFF),
      foregroundColor: Colors.white,
      disabledForegroundColor: Colors.white54,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      minimumSize: Size.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
    ),
    onPressed: onPressed,
    child: Text(label, style: const TextStyle(fontSize: 12.5)),
  );

  Color _fpsColor(PerfLiveMetrics m) {
    if (m.idle) return Colors.white54;
    final rate = 1000 / _monitor.budgetMs;
    if (m.fps >= rate * 0.9) return _good;
    if (m.fps >= rate * 0.5) return _warn;
    return _bad;
  }

  Color _costColor(double ms, double budget) {
    if (ms <= budget) return _good;
    if (ms <= budget * 2) return _warn;
    return _bad;
  }
}
