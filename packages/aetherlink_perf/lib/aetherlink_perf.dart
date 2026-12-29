/// Aetherlink in-app performance monitor.
///
/// A dependency-free package that works in release builds and:
/// - splits each frame into its UI-thread and raster costs, per page and per
///   activity (scrolling, dragging, opening a page, streaming a reply);
/// - notices UI-thread stalls that never show up in frame timings;
/// - times database calls the host passes through [PerfMonitor.traceQuery];
/// - watches memory, needless drawing, oversized images and tree size;
/// - turns all of it into a ranked list of problems with evidence; and
/// - produces report files the host can package and share.
///
/// Typical wiring:
/// ```dart
/// // In MaterialApp.builder:
/// PerfOverlayHost(enabled: enabled, onExport: exportReport, child: child);
///
/// // Toggle collection with the same flag:
/// enabled ? PerfMonitor.instance.start() : PerfMonitor.instance.stop();
///
/// // Report context from the app:
/// PerfMonitor.instance.setRoute('/chat');
/// ```
library;

export 'src/diagnostics.dart' show PerfMarker, PerfLayer, PerfWork;
export 'src/baseline.dart' show PerfBaseline, PerfComparison;
export 'src/frame_collector.dart' show JankIncident, SceneStats;
export 'src/models/perf_context.dart';
export 'src/models/perf_models.dart';
export 'src/perf_monitor.dart'
    show PerfActionTracker, PerfLiveMetrics, PerfMonitor, PerfRouteObserver;
export 'src/perf_report.dart' show PerfReport;
export 'src/ui/perf_overlay.dart'
    show PerfOverlay, PerfOverlayHost, PerfBaselineControls;
