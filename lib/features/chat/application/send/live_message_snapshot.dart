import 'dart:collection';

import 'package:freezed_annotation/freezed_annotation.dart';

import 'package:aetherlink_flutter/features/chat/application/chat_state.dart';

/// One immutable history per single-writer turn. Never chain snapshots: older
/// deltas must be collectible even while a long response is still streaming.
final class LiveMessageHistory {
  LiveMessageHistory(List<ChatMessageView> views, String id)
    : _base = List<ChatMessageView>.unmodifiable(views),
      index = views.indexWhere((v) => v.id == id);

  final List<ChatMessageView> _base;
  final int index;

  bool accepts(ChatMessageView view) {
    if (index < 0) return false;
    final original = _base[index];
    return original.id == view.id &&
        original.role == view.role &&
        original.askId == view.askId &&
        original.siblingsGroupId == view.siblingsGroupId;
  }

  LiveMessageSnapshot withReply(ChatMessageView reply) =>
      LiveMessageSnapshot._(this, reply);
}

/// Freezed preserves this read-only view rather than wrapping it on each read.
final class LiveMessageSnapshot
    extends EqualUnmodifiableListView<ChatMessageView> {
  LiveMessageSnapshot._(this.history, this.reply)
    : super(_ReplyList(history, reply));

  final LiveMessageHistory history;
  final ChatMessageView reply;
}

final class _ReplyList extends ListBase<ChatMessageView> {
  _ReplyList(this.history, this.reply);

  final LiveMessageHistory history;
  final ChatMessageView reply;

  @override
  int get length => history._base.length;

  @override
  ChatMessageView operator [](int index) =>
      index == history.index ? reply : history._base[index];

  @override
  set length(int value) => throw UnsupportedError('Immutable snapshot');

  @override
  void operator []=(int index, ChatMessageView value) =>
      throw UnsupportedError('Immutable snapshot');
}
