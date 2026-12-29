import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../diagnostics.dart';
import '../models/perf_context.dart';
import '../models/perf_models.dart';
import '../perf_monitor.dart';

/// Packages the current report and hands it to the user.
typedef PerfExportCallback = Future<void> Function();
typedef PerfBaselineCallback = Future<void> Function(bool save);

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
    this.onBaseline,
  });

  final Widget child;
  final bool enabled;
  final PerfExportCallback? onExport;
  final PerfBaselineCallback? onBaseline;

  @override
  Widget build(BuildContext context) {
    if (!enabled) return child;
    return Stack(
      textDirection: TextDirection.ltr,
      fit: StackFit.expand,
      children: [
        child,
        PerfOverlay(onExport: onExport, onBaseline: onBaseline),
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
  const PerfOverlay({super.key, this.onExport, this.onBaseline});

  final PerfExportCallback? onExport;
  final PerfBaselineCallback? onBaseline;

  @override
  State<PerfOverlay> createState() => _PerfOverlayState();
}

class _PerfOverlayState extends State<PerfOverlay> {
  // Remembered for the session so the panel keeps its spot across rebuilds.
  static Offset _position = const Offset(12, 80);
  static bool _expanded = false;

  final PerfMonitor _monitor = PerfMonitor.instance;
  bool _exporting = false;
  final _action = PerfActionTracker();
  final _pointers = <int>{};

  void _release(PointerEvent event) {
    _pointers.remove(event.pointer);
    if (_pointers.isEmpty) _action.end(cancelled: event is PointerCancelEvent);
  }

  @override
  void dispose() {
    _action.end(cancelled: true);
    super.dispose();
  }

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
    final padding = media.padding;
    final insets = media.viewInsets;
    final left = math.max(padding.left, insets.left);
    final top = math.max(padding.top, insets.top);
    final right = media.size.width - math.max(padding.right, insets.right);
    final bottom = media.size.height - math.max(padding.bottom, insets.bottom);
    if (right <= left || bottom <= top) return const SizedBox.shrink();
    final safe = Rect.fromLTRB(left, top, right, bottom);
    final width = safe.width.clamp(216.0, 288.0);
    final height = safe.height.clamp(140.0, 510.0);
    return Positioned.fill(
      child: CustomSingleChildLayout(
        delegate: _OverlayLayout(safe, _position),
        child: Listener(
          onPointerDown: (event) {
            if (!_action.isActive) _pointers.clear();
            _pointers.add(event.pointer);
            _action.start(PerfAction.monitorControl);
          },
          onPointerUp: _release,
          onPointerCancel: _release,
          child: ListenableBuilder(
            listenable: Listenable.merge([_monitor.live, _monitor.issues]),
            builder: (context, _) => _monitor.measure(PerfWork.overlay, () {
              _monitor.mark(PerfMarker.overlayBuild);
              final m = _monitor.live.value;
              final issues = _monitor.issues.value;
              return FittedBox(
                fit: BoxFit.scaleDown,
                child: Material(
                  color: const Color(0xFF1E1E1E),
                  borderRadius: BorderRadius.circular(_expanded ? 12 : 10),
                  clipBehavior: Clip.antiAlias,
                  child: Container(
                    width: _expanded ? width : null,
                    constraints: _expanded
                        ? BoxConstraints(maxHeight: height)
                        : null,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(_expanded ? 12 : 10),
                      border: Border.all(color: const Color(0x1AFFFFFF)),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: _expanded
                          ? CrossAxisAlignment.stretch
                          : CrossAxisAlignment.start,
                      children: [
                        _titleBar(m, issues, safe),
                        if (_expanded)
                          Flexible(
                            child: SingleChildScrollView(
                              primary: false,
                              child: _body(m, issues),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              );
            }),
          ),
        ),
      ),
    );
  }

  Widget _titleBar(PerfLiveMetrics m, List<PerfIssue> issues, Rect safe) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanStart: (d) {
        _position = d.globalPosition - d.localPosition;
        _action.start(PerfAction.monitorDrag);
      },
      onPanCancel: () {
        if (_pointers.isEmpty) _action.end(cancelled: true);
      },
      onPanEnd: (_) => _action.end(),
      onPanUpdate: (d) => setState(() {
        final next = _position + d.delta;
        _position = Offset(
          next.dx.clamp(safe.left, safe.right),
          next.dy.clamp(safe.top, safe.bottom),
        );
      }),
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
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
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
          if (m.scene != null)
            Text(
              '最近帧 · ${m.scene}',
              style: const TextStyle(color: Colors.white70, fontSize: 12),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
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
            '绘制前等待',
            '${m.rasterWaitMs.toStringAsFixed(1)} ms',
            _costColor(m.rasterWaitMs, budget),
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
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (widget.onExport != null)
                _button(
                  _exporting ? '打包中…' : _exportResult ?? '打包并分享报告',
                  _exporting ? null : _export,
                ),
              _button('重新采集', _exporting ? null : _monitor.clear),
            ],
          ),
          if (widget.onBaseline != null)
            PerfBaselineControls(onChanged: widget.onBaseline!, compact: true),
        ],
      ),
    );
  }

  Widget _row(String label, String value, Color color) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Flexible(
            flex: 2,
            child: Text(
              label,
              style: const TextStyle(color: Colors.white, fontSize: 12.5),
            ),
          ),
          Flexible(
            flex: 2,
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: TextStyle(
                color: color,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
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

/// 角标宽度随帧率、问题数量和系统字号改变，按布局后的真实尺寸限制位置。
class _OverlayLayout extends SingleChildLayoutDelegate {
  const _OverlayLayout(this.safe, this.position);
  final Rect safe;
  final Offset position;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.loose(
        Size(
          math.max(0.0, math.min(constraints.maxWidth, safe.right) - safe.left),
          math.max(
            0.0,
            math.min(constraints.maxHeight, safe.bottom) - safe.top,
          ),
        ),
      );

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final maxX = math.min(size.width, safe.right) - childSize.width;
    final maxY = math.min(size.height, safe.bottom) - childSize.height;
    return Offset(
      position.dx.clamp(math.min(safe.left, maxX), maxX),
      position.dy.clamp(math.min(safe.top, maxY), maxY),
    );
  }

  @override
  bool shouldRelayout(_OverlayLayout oldDelegate) =>
      oldDelegate.position != position || oldDelegate.safe != safe;
}

class PerfBaselineControls extends StatefulWidget {
  const PerfBaselineControls({
    required this.onChanged,
    this.compact = false,
    super.key,
  });
  final PerfBaselineCallback onChanged;
  final bool compact;

  @override
  State<PerfBaselineControls> createState() => _PerfBaselineControlsState();
}

class _PerfBaselineControlsState extends State<PerfBaselineControls> {
  bool _busy = false;
  String? _feedback;
  int? _session;
  int _revision = 0;

  Future<void> _change(bool save) async {
    setState(() {
      _busy = true;
      _feedback = null;
    });
    final session = PerfMonitor.instance.session;
    final revision = ++_revision;
    String message;
    try {
      await widget.onChanged(save);
      message = save ? '已存基线，重新采集后可对比' : '已清除基线';
    } on FormatException catch (error) {
      message = error.message;
    } catch (_) {
      message = '基线更新失败，请重试';
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _feedback = message;
        _session = session;
      });
      await Future<void>.delayed(const Duration(seconds: 3));
      if (mounted && revision == _revision) setState(() => _feedback = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final monitor = PerfMonitor.instance;
    final baseline = monitor.baseline;
    final style = widget.compact
        ? const TextStyle(fontSize: 12, color: Colors.white70)
        : Theme.of(context).textTheme.bodySmall;
    final buttonStyle = widget.compact
        ? TextButton.styleFrom(
            foregroundColor: Colors.lightBlueAccent,
            minimumSize: Size.zero,
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          )
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          children: [
            TextButton(
              style: buttonStyle,
              onPressed: _busy ? null : () => _change(true),
              child: Text(baseline == null ? '保存基线' : '更新基线'),
            ),
            if (baseline != null)
              TextButton(
                style: buttonStyle,
                onPressed: _busy ? null : () => _change(false),
                child: const Text('清除基线'),
              ),
          ],
        ),
        if (_feedback != null && _session == monitor.session)
          Text(_feedback!, style: style)
        else if (baseline != null)
          Text(
            '基线 ${baseline.createdAt.toString().substring(0, 16)} · ${baseline.refreshRate.round()} Hz · ${baseline.sceneCount} 个场景'
            '${widget.compact ? '，对比见报告' : ''}',
            style: style,
          ),
      ],
    );
  }
}
