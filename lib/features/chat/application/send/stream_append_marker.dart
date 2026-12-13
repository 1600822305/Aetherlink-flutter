import 'package:aetherlink_flutter/features/chat/domain/entities/message_block.dart';

/// Identity of one append-only buffer lifetime, never persisted with the block.
class StreamAppendMarker {
  static final _markers = Expando<StreamAppendMarker>();

  static StreamAppendMarker? of(MessageBlock block) => _markers[block];

  void mark(MessageBlock block) => _markers[block] = this;
}
