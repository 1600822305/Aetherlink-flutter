import 'package:aetherlink_perf/aetherlink_perf.dart';
import 'package:flutter/widgets.dart';

import 'package:aetherlink_flutter/shared/widgets/deferred_content.dart';

/// Forwards a host message list's scroll start/end to [PerfMonitor] and
/// [DeferredContentScheduler]. Only the list itself (depth 0) counts: nested
/// horizontal scrollables (code blocks, tables) bubble up too and would flip
/// the state mid-scroll.
void reportHostScrolling(
  ScrollNotification n, {
  PerfActionTracker? tracker,
  String? route,
  PerfAction action = PerfAction.messageScroll,
}) {
  if (n.depth != 0) return;
  if (n is ScrollStartNotification) {
    if (tracker == null) {
      PerfMonitor.instance.setScrolling(true);
    } else if (route == null || PerfMonitor.instance.context.route == route) {
      tracker.start(action);
    }
    DeferredContentScheduler.instance.setScrolling(true);
  } else if (n is ScrollEndNotification) {
    resetHostScrolling(tracker: tracker, cancelled: false);
  }
}

/// Clears the scrolling state. Called when a host list is disposed: a list
/// torn down mid-scroll never delivers its ScrollEnd, which would leave the
/// global scheduler stuck on its reduced budget.
void resetHostScrolling({PerfActionTracker? tracker, bool cancelled = true}) {
  if (tracker == null) {
    PerfMonitor.instance.setScrolling(false);
  } else {
    tracker.end(cancelled: cancelled);
  }
  DeferredContentScheduler.instance.setScrolling(false);
}

/// 话题页有多个独立滚动区域，不能改变消息列表的延迟渲染状态。
class TopicScrollMonitor extends StatefulWidget {
  const TopicScrollMonitor({
    required this.child,
    required this.isVisible,
    super.key,
  });
  final bool Function() isVisible;
  final Widget child;

  @override
  State<TopicScrollMonitor> createState() => _TopicScrollMonitorState();
}

class _TopicScrollMonitorState extends State<TopicScrollMonitor> {
  final _tracker = PerfActionTracker();
  final _active = <BuildContext>{};
  bool _checking = false;

  // 搜索结果、分组或整个列表被替换时，旧 Scrollable 可能没有结束通知。
  void _checkSources(Duration _) {
    _checking = false;
    if (!mounted) return;
    if (!_tracker.isActive || !widget.isVisible()) {
      _active.clear();
    } else {
      _active.removeWhere((source) => !source.mounted);
    }
    if (_active.isEmpty) {
      _tracker.end(cancelled: true);
    } else {
      _watchSources();
    }
  }

  void _watchSources() {
    if (_checking) return;
    _checking = true;
    WidgetsBinding.instance.addPostFrameCallback(_checkSources);
  }

  @override
  void dispose() {
    _tracker.end(cancelled: true);
    _active.clear();
    super.dispose();
  }

  bool _report(ScrollNotification n) {
    if (!PerfMonitor.instance.isCollecting ||
        n.depth != 0 ||
        n.metrics.axis != Axis.vertical) {
      return false;
    }
    final source = n.context;
    if (n is ScrollStartNotification && source != null && widget.isVisible()) {
      if (!_tracker.isActive) _active.clear();
      _active.add(source);
      _tracker.start(PerfAction.topicScroll);
      _watchSources();
    } else if (n is ScrollEndNotification) {
      _active.remove(n.context);
      if (_active.isEmpty) _tracker.end();
    }
    return false;
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollNotification>(
        onNotification: _report,
        child: widget.child,
      );
}
