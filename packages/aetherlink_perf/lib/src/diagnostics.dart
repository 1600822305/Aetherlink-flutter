import 'dart:math' as math;

import 'models/perf_context.dart';

/// 只接受固定标签，不能把消息、用户标识或组件参数带进报告。
enum PerfMarker {
  appBuild('应用根构建'),
  appearanceBuild('外观设置构建'),
  chatBuild('聊天页构建'),
  messagesBuild('消息列表构建'),
  bubbleBuild('消息气泡构建'),
  eventsBuild('事件流构建'),
  topicsBuild('话题列表构建'),
  topicRowBuild('话题行构建'),
  sidebarBuild('侧栏布局组件构建'),
  navigationPulse('对话导航呼吸'),
  sidebarTick('侧栏动画'),
  sidebarTargetOpen('悬浮侧栏目标展开'),
  sidebarTargetClosed('悬浮侧栏目标收起'),
  petTick('悬浮宠物动画'),
  overlayBuild('监控浮窗构建'),
  panelBuild('性能面板构建'),
  contentLayout('主页面布局'),
  drawerLayout('侧栏布局'),
  contentPaint('主页面绘制'),
  drawerPaint('侧栏绘制'),
  contentCapture('主页面首次制图'),
  drawerCapture('侧栏首次制图'),
  contentRefresh('主页面重新制图'),
  drawerRefresh('侧栏重新制图'),
  contentDrop('主页面缓存释放'),
  drawerDrop('侧栏缓存释放'),
  contentBypass('主页面缓存跳过'),
  drawerBypass('侧栏缓存跳过'),
  contentReuse('主页面复用缓存等待刷新'),
  drawerReuse('侧栏复用缓存等待刷新');

  const PerfMarker(this.label);
  final String label;

  bool get isCapture =>
      this == contentCapture ||
      this == drawerCapture ||
      this == contentRefresh ||
      this == drawerRefresh;
}

enum PerfLayer {
  content(
    PerfMarker.contentLayout,
    PerfMarker.contentPaint,
    PerfMarker.contentCapture,
    PerfMarker.contentRefresh,
    PerfMarker.contentDrop,
    PerfMarker.contentBypass,
    PerfMarker.contentReuse,
  ),
  drawer(
    PerfMarker.drawerLayout,
    PerfMarker.drawerPaint,
    PerfMarker.drawerCapture,
    PerfMarker.drawerRefresh,
    PerfMarker.drawerDrop,
    PerfMarker.drawerBypass,
    PerfMarker.drawerReuse,
  );

  const PerfLayer(
    this.layout,
    this.paint,
    this.capture,
    this.refresh,
    this.drop,
    this.bypass,
    this.reuse,
  );
  final PerfMarker layout, paint, capture, refresh, drop, bypass, reuse;
}

enum PerfWork {
  timings('接收帧数据'),
  tick('刷新实时指标'),
  detection('分析问题'),
  query('记录查询统计'),
  tree('导出时扫描组件树'),
  overlay('浮窗构建函数'),
  panel('面板构建函数'),
  probe('记录组件与动画标记'),
  frame('记录帧上下文'),
  snapshot('生成导出快照');

  const PerfWork(this.label);
  final String label;
}

class PerfCost {
  int count = 0;
  int totalUs = 0;
  int maxUs = 0;

  void add(int us) {
    count++;
    totalUs += us;
    maxUs = math.max(maxUs, us);
  }

  Map<String, int> toJson() => {
    'count': count,
    'totalUs': totalUs,
    'maxUs': maxUs,
  };
}

class PerfTrace {
  final counts = <PerfMarker, int>{};
  final captures = <({PerfMarker marker, int atUs, int syncUs, int pixels})>[];
  late PerfContext context;
  PerfActivity? finishingAction;
  int? actionEndedUs;
  late int segment;
  late double budgetMs;
  int omittedCaptures = 0;

  void add(PerfMarker marker, [int n = 1]) {
    counts[marker] = (counts[marker] ?? 0) + n;
  }

  String get summary =>
      counts.entries.map((e) => '${e.key.name}=${e.value}').join('|');

  String get captureSummary => captures
      .map((c) => '${c.marker.name}@${c.atUs}:${c.syncUs}:${c.pixels}')
      .join('|');

  Map<String, dynamic> toJson() => {
    'markers': {for (final e in counts.entries) e.key.name: e.value},
    if (omittedCaptures != 0) 'omittedCaptures': omittedCaptures,
    if (captures.isNotEmpty)
      'captures': [
        for (final c in captures)
          {
            'marker': c.marker.name,
            'atUs': c.atUs,
            'syncUs': c.syncUs,
            'pixels': c.pixels,
          },
      ],
  };
}

/// Release 模式下帧耗时可能晚一秒才到，标记按引擎帧号对齐。
class PerfTraceLog {
  static const _kCapacity = 512;
  final _pending = <int, PerfTrace>{};
  final _work = <PerfWork, PerfCost>{};
  int evicted = 0;

  int? get latest => _pending.keys.lastOrNull;
  int get pending => _pending.length;

  void record(int number, PerfTrace trace) {
    if (number <= 0 || _pending.containsKey(number)) return;
    if (_pending.length >= _kCapacity) {
      _pending.remove(_pending.keys.first);
      evicted++;
    }
    _pending[number] = trace;
  }

  PerfTrace? take(int number) => _pending.remove(number);

  void discardThrough(int number) {
    while (_pending.isNotEmpty && _pending.keys.first <= number) {
      _pending.remove(_pending.keys.first);
      evicted++;
    }
  }

  void recordWork(PerfWork work, int us) {
    (_work[work] ??= PerfCost()).add(us);
  }

  Map<String, int> cost(PerfWork work) => _work[work]?.toJson() ?? const {};

  Map<PerfWork, Map<String, int>> get overhead => {
    for (final e in _work.entries) e.key: e.value.toJson(),
  };

  void clear() {
    _pending.clear();
    _work.clear();
    evicted = 0;
  }
}

class MarkerStats {
  int count = 0;
  int frames = 0;
  int slowFrames = 0;
  int waitFrames = 0;
  int nextFrameSamples = 0;
  int nextSlowFrames = 0;
  int captureSamples = 0;
  int totalSyncUs = 0;
  int? _lastCaptureUs;
  int? minCaptureIntervalUs;
  int maxSyncUs = 0;
  int maxPixels = 0;
  int? lastMs;
  int? minIntervalMs;

  MarkerStats snapshot() => MarkerStats()
    ..count = count
    ..frames = frames
    ..slowFrames = slowFrames
    ..waitFrames = waitFrames
    ..nextFrameSamples = nextFrameSamples
    ..nextSlowFrames = nextSlowFrames
    ..captureSamples = captureSamples
    ..totalSyncUs = totalSyncUs
    ..minCaptureIntervalUs = minCaptureIntervalUs
    ..maxSyncUs = maxSyncUs
    ..maxPixels = maxPixels
    ..lastMs = lastMs
    ..minIntervalMs = minIntervalMs;

  void recordCapture(int atUs, int syncUs, int pixels) {
    captureSamples++;
    totalSyncUs += syncUs;
    maxSyncUs = math.max(maxSyncUs, syncUs);
    maxPixels = math.max(maxPixels, pixels);
    final last = _lastCaptureUs;
    if (last != null && atUs > last) {
      final interval = atUs - last;
      minCaptureIntervalUs = math.min(
        minCaptureIntervalUs ?? interval,
        interval,
      );
    }
    _lastCaptureUs = atUs;
  }

  void record(int n, int atMs, {required bool slow, required bool waited}) {
    count += n;
    frames++;
    if (slow) slowFrames++;
    if (waited) waitFrames++;
    if (lastMs case final last? when atMs > last) {
      minIntervalMs = math.min(minIntervalMs ?? (atMs - last), atMs - last);
    }
    lastMs = atMs;
  }

  Map<String, dynamic> toJson() => {
    'count': count,
    'frames': frames,
    'slowFrames': slowFrames,
    'waitFrames': waitFrames,
    'nextFrameSamples': nextFrameSamples,
    'nextSlowFrames': nextSlowFrames,
    if (captureSamples > 0) ...{
      'captureSamples': captureSamples,
      'totalSyncUs': totalSyncUs,
      'maxSyncUs': maxSyncUs,
      if (minCaptureIntervalUs != null)
        'minCaptureIntervalUs': minCaptureIntervalUs,
    },
    if (maxPixels > 0) 'maxPixels': maxPixels,
    if (minIntervalMs != null) 'minIntervalMs': minIntervalMs,
  };
}
