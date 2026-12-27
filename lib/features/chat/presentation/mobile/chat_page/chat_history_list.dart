import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 只在用户向上翻页时保留原第一条消息的位置。列表总高度含未布局行的
/// 估值，不能用它的差值补偿滚动。
class ChatHistoryList extends ListView {
  ChatHistoryList({
    super.key,
    required super.controller,
    required super.physics,
    required super.scrollCacheExtent,
    required super.padding,
    required super.itemCount,
    required super.itemBuilder,
    required super.findChildIndexCallback,
    required this.historyAnchor,
  }) : super.builder();

  final ValueKey<String>? historyAnchor;

  @override
  Widget buildChildLayout(BuildContext context) =>
      _HistorySliver(delegate: childrenDelegate, anchor: historyAnchor);
}

class _HistorySliver extends SliverList {
  const _HistorySliver({required super.delegate, required this.anchor});

  final ValueKey<String>? anchor;

  @override
  RenderSliverList createRenderObject(BuildContext context) =>
      _RenderHistoryList(childManager: context as SliverMultiBoxAdaptorElement);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderHistoryList renderObject,
  ) {
    final key = anchor;
    renderObject.preparePrepend(
      key == null ? null : delegate.findIndexByKey(key),
    );
  }
}

class _RenderHistoryList extends RenderSliverList {
  _RenderHistoryList({required super.childManager});

  int? _anchorIndex;
  double _oldOffset = 0;

  void preparePrepend(int? newIndex) {
    _anchorIndex = null;
    // 翻页前第 0 行是加载提示，第 1 行是原窗口的第一条消息。
    final loader = firstChild;
    if (newIndex == null || loader == null || indexOf(loader) != 0) return;
    final firstMessage = childAfter(loader);
    if (firstMessage == null || indexOf(firstMessage) != 1) return;
    final offset = childScrollOffset(firstMessage);
    if (offset == null) return;
    _anchorIndex = newIndex;
    _oldOffset = offset;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    final anchor = _anchorIndex;
    _anchorIndex = null;
    if (anchor != null && firstChild != null && indexOf(firstChild!) == 0) {
      final delta = (_measurePrefix(anchor) ?? _oldOffset) - _oldOffset;
      if (delta.abs() > precisionErrorTolerance) {
        geometry = SliverGeometry(scrollOffsetCorrection: delta);
        return;
      }
    }
    super.performLayout();
  }

  // 只量到原窗口的第一条消息为止。最后一页的加载行可能消失或变成系统提示。
  double? _measurePrefix(int end) {
    final boxConstraints = constraints.asBoxConstraints();
    var offset = 0.0;
    RenderBox? previous;
    for (var i = 0; i < end; i++) {
      var child = previous == null ? firstChild : childAfter(previous);
      if (child == null || indexOf(child) != i) {
        child = insertAndLayoutChild(
          boxConstraints,
          after: previous,
          parentUsesSize: true,
        );
        if (child == null) return null;
      } else {
        child.layout(boxConstraints, parentUsesSize: true);
      }
      (child.parentData! as SliverMultiBoxAdaptorParentData).layoutOffset =
          offset;
      offset += paintExtentOf(child);
      previous = child;
    }
    return offset;
  }
}
