enum PerfAction {
  sidebarDrag('侧栏拖动'),
  sidebarSettle('侧栏回弹'),
  sidebarToggle('侧栏开合'),
  sidebarResize('侧栏调宽'),
  topicScroll('话题列表滚动'),
  messageScroll('消息列表滚动'),
  eventScroll('事件流滚动'),
  monitorDrag('性能浮窗拖动'),
  monitorControl('操作性能浮窗'),
  devToolsDrag('开发工具按钮拖动'),
  petDrag('宠物浮窗拖动'),
  navigationDrag('对话导航拖动');

  const PerfAction(this.label);
  final String label;
}

enum PerfSidebarMode {
  floating('悬浮'),
  overlay('覆盖'),
  push('推开'),
  docked('常驻');

  const PerfSidebarMode(this.label);
  final String label;
}

typedef PerfActivity = ({PerfAction action, PerfSidebarMode? mode});

/// What the app was doing at a moment, attached to every frame so a problem can
/// be blamed on a concrete situation ("scrolling the chat while a reply
/// streams") instead of the session as a whole.
class PerfContext {
  const PerfContext({
    this.isForeground = true,
    this.route,
    this.operation,
    this.streaming = false,
    this.scrolling = false,
    this.touching = false,
    this.messages,
    this.transitionUs,
  });

  final bool isForeground;

  /// Current router location (e.g. `/chat`), if reported by the host app.
  final String? route;
  final PerfActivity? operation;

  /// Whether a model response is being streamed.
  final bool streaming;

  /// Whether the host's main list is being dragged or flung.
  final bool scrolling;

  /// Whether a finger is down, or was a moment ago.
  final bool touching;

  /// Number of messages in the visible conversation, if reported.
  final int? messages;

  /// When the last page or dialog change started, on the engine clock.
  final int? transitionUs;

  static const PerfContext empty = PerfContext();

  /// How long after a page change frames still count as part of opening it.
  static const int _transitionSpanUs = 800000;

  PerfScene sceneAt(int us) {
    final since = transitionUs;
    final transition =
        since != null && us >= since && us - since < _transitionSpanUs;
    return PerfScene(
      route: route,
      operation: operation,
      transition: operation == null && transition,
      scrolling: operation == null && scrolling && !transition,
      touching: operation == null && touching && !transition && !scrolling,
      streaming: streaming,
    );
  }

  PerfContext copyWith({
    String? route,
    PerfActivity? operation,
    bool clearOperation = false,
    bool? streaming,
    bool? scrolling,
    bool? touching,
    int? messages,
    int? transitionUs,
  }) => PerfContext(
    isForeground: isForeground,
    route: route ?? this.route,
    operation: clearOperation ? null : operation ?? this.operation,
    streaming: streaming ?? this.streaming,
    scrolling: scrolling ?? this.scrolling,
    touching: touching ?? this.touching,
    messages: messages ?? this.messages,
    transitionUs: transitionUs ?? this.transitionUs,
  );

  @override
  bool operator ==(Object other) =>
      other is PerfContext &&
      other.isForeground == isForeground &&
      other.route == route &&
      other.operation == operation &&
      other.streaming == streaming &&
      other.scrolling == scrolling &&
      other.touching == touching &&
      other.messages == messages &&
      other.transitionUs == transitionUs;

  @override
  int get hashCode => Object.hash(
    isForeground,
    route,
    operation,
    streaming,
    scrolling,
    touching,
    messages,
    transitionUs,
  );
}

/// A page plus what the user was doing on it: the unit all statistics are
/// grouped by.
class PerfScene {
  const PerfScene({
    this.route,
    this.operation,
    this.transition = false,
    this.scrolling = false,
    this.touching = false,
    this.streaming = false,
  });

  final String? route;
  final PerfActivity? operation;

  /// At most one of these three is set, so equal labels mean equal scenes.
  final bool transition;
  final bool scrolling;
  final bool touching;
  final bool streaming;

  /// The user is moving something, so every refresh should bring a new frame.
  bool get isMotion => operation != null || transition || scrolling || touching;

  /// Nothing should be drawing continuously here.
  bool get isQuiet => !isMotion && !streaming;

  String get activity {
    final parts = [
      if (operation case final op?)
        '${op.mode?.label ?? ''}${op.action.label}'
      else if (transition)
        '切换页面'
      else if (scrolling)
        '滚动'
      else if (touching)
        '触摸拖动',
      if (streaming) '生成回复',
    ];
    return parts.isEmpty ? '无操作' : parts.join(' + ');
  }

  String get label => '${route ?? '未知页面'} · $activity';

  @override
  bool operator ==(Object other) =>
      other is PerfScene &&
      other.route == route &&
      other.operation == operation &&
      other.transition == transition &&
      other.scrolling == scrolling &&
      other.touching == touching &&
      other.streaming == streaming;

  @override
  int get hashCode =>
      Object.hash(route, operation, transition, scrolling, touching, streaming);
}
