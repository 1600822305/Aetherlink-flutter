import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/features/chat/application/chat_controller.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_state.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_status.dart';
import 'package:aetherlink_flutter/shared/widgets/deferred_content.dart';

/// Defers a whole message row's first build behind a skeleton bubble.
///
/// Row-count windowing and in-bubble [DeferredContent] still leave one cost
/// on the entry frame: assembling the bubble chrome + parsing its (possibly
/// many) blocks — a single multi-round tool-call message can blow the frame
/// budget alone. Heavy *terminal* rows therefore mount as a fixed-height
/// skeleton and are swapped in by [DeferredContentScheduler] over the next
/// frames (LIFO — rows near the viewport first). Streaming / cheap rows
/// build inline so live output and short chats never flash a skeleton.
/// `KeepAliveItem` keeps materialized rows alive, so this only ever happens
/// on the row's first mount (topic entry / history reveal).
class DeferredBubble extends ConsumerStatefulWidget {
  const DeferredBubble({super.key, required this.rowIds, required this.child});

  final List<String> rowIds;
  final Widget child;

  /// Rows costing at most this (≈ source characters) build inline.
  static const int _inlineCostThreshold = 2000;

  /// Measured cost of a row's avatar, name and toolbar, in the same unit. Eight
  /// short rows still fit in one frame, so a short topic appears whole instead
  /// of shifting down as earlier rows arrive.
  static const int _chromeCost = 350;

  /// What the row for [rowIds] adds to the frame that mounts it. Rows past the
  /// inline threshold start as a skeleton, so their text costs nothing yet.
  static int mountCost(AsyncValue<ChatState> state, List<String> rowIds) {
    final (:cost, :terminal) = _contentCost(state, rowIds);
    if (terminal && cost > _inlineCostThreshold) return _chromeCost;
    // Every message has at least one block; the chrome already covers it.
    return math.max(_chromeCost, _chromeCost + cost - 300 * rowIds.length);
  }

  static ({int cost, bool terminal}) _contentCost(
    AsyncValue<ChatState> state,
    List<String> rowIds,
  ) {
    var cost = 0;
    for (final id in rowIds) {
      final view = state.messageById(id);
      if (view == null) continue;
      if (view.status != MessageStatus.success &&
          view.status != MessageStatus.error) {
        return (cost: cost, terminal: false);
      }
      cost +=
          view.text.length + view.thinking.length + view.blocks.length * 300;
    }
    return (cost: cost, terminal: true);
  }

  @override
  ConsumerState<DeferredBubble> createState() => _DeferredBubbleState();
}

class _DeferredBubbleState extends ConsumerState<DeferredBubble> {
  bool _materialized = false;
  DeferredContentEntry? _entry;
  double? _compensateFrom;
  double _estimatedHeight = 120;

  @override
  void initState() {
    super.initState();
    final (:cost, :terminal) = DeferredBubble._contentCost(
      ref.read(chatControllerProvider),
      widget.rowIds,
    );
    if (!terminal || cost <= DeferredBubble._inlineCostThreshold) {
      _materialized = true;
      return;
    }
    _estimatedHeight = (cost * 0.5).clamp(120.0, 2000.0);
    // The bubble's own build is cheap once its heavy content re-defers
    // internally (chunked markdown / code placeholders) — enqueue at a capped
    // cost so a giant bubble doesn't starve the scheduler for many frames.
    _entry = DeferredContentScheduler.instance.enqueue(
      math.min(cost, 3000),
      _materialize,
    );
  }

  void _materialize() {
    _entry = null;
    if (!mounted) return;
    _compensateFrom = materializationBaseline(context);
    setState(() => _materialized = true);
  }

  @override
  void dispose() {
    _entry?.cancel();
    _entry = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_materialized) {
      final baseline = _compensateFrom;
      if (baseline == null) return widget.child;
      return MaterializationShift(
        previousExtent: baseline,
        child: widget.child,
      );
    }
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Container(
        width: double.infinity,
        height: _estimatedHeight,
        decoration: BoxDecoration(
          color: cs.onSurface.withValues(alpha: 0.04),
          borderRadius: BorderRadius.circular(16),
        ),
      ),
    );
  }
}
