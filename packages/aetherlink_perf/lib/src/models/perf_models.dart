/// Immutable value types shared by the collectors, the issue detector and the
/// report. Plain Dart so the package stays dependency-free.
library;

/// Which part of the pipeline made a frame late; the fix differs for each.
enum FrameBound {
  /// `buildDuration`: build/layout on the UI thread.
  build('构建'),

  /// `rasterDuration`: painting on the raster thread.
  raster('绘制'),

  /// The UI thread was still busy with other work when the frame was due.
  blocked('被其他任务占住');

  const FrameBound(this.label);

  final String label;
}

/// A distribution summary for one metric.
class Stat {
  const Stat({
    required this.avg,
    required this.p50,
    required this.p95,
    required this.p99,
    required this.max,
  });

  final double avg;
  final double p50;
  final double p95;
  final double p99;
  final double max;

  Map<String, dynamic> toJson() => {
    'avg': round1(avg),
    'p50': round1(p50),
    'p95': round1(p95),
    'p99': round1(p99),
    'max': round1(max),
  };
}

enum PerfSeverity {
  critical('严重'),
  high('明显'),
  medium('一般'),
  low('轻微');

  const PerfSeverity(this.label);

  final String label;
}

enum PerfIssueKind {
  jank,
  rasterWait,
  stall,
  lowFrameRate,
  slowQuery,
  queryQueue,
  queryBurst,
  idleRendering,
  memoryGrowth,
  imageCachePressure,
  oversizedImage,
  hugeTree,
}

/// One detected problem, phrased for a person first and an AI second.
class PerfIssue {
  const PerfIssue({
    required this.kind,
    required this.severity,
    required this.subject,
    required this.title,
    required this.evidence,
    required this.advice,
    this.count = 1,
    this.lastAtMs,
  });

  final PerfIssueKind kind;
  final PerfSeverity severity;

  /// What the issue is about (scene, SQL…); with [kind] it identifies the issue
  /// across repeated detections.
  final String subject;
  final String title;
  final List<String> evidence;
  final String advice;
  final int count;

  /// Milliseconds into the session it was last seen.
  final int? lastAtMs;

  String get key => '${kind.name}|$subject';

  bool get isSevere =>
      severity == PerfSeverity.critical || severity == PerfSeverity.high;

  Map<String, dynamic> toJson() => {
    'severity': severity.name,
    'kind': kind.name,
    'title': title,
    'count': count,
    if (lastAtMs != null) 'lastAtSec': round1(lastAtMs! / 1000),
    'evidence': evidence,
    'advice': advice,
  };
}

double round1(double v) => (v * 10).roundToDouble() / 10;
