import 'package:flutter/widgets.dart';

/// Only user choices survive row eviction. Never retain widgets or payloads.
class MessageExpansionMemory {
  static const _kLimit = 512;
  final _entries = <Object, bool>{};

  bool? read(Object key) => _entries[key];

  void write(Object key, bool value) {
    _entries.remove(key);
    _entries[key] = value;
    if (_entries.length > _kLimit) _entries.remove(_entries.keys.first);
  }
}

class MessageExpansionScope extends InheritedWidget {
  const MessageExpansionScope({
    required this.memory,
    required this.rowId,
    required super.child,
    super.key,
  });

  final MessageExpansionMemory memory;
  final String rowId;

  @override
  bool updateShouldNotify(MessageExpansionScope oldWidget) =>
      memory != oldWidget.memory || rowId != oldWidget.rowId;
}

mixin RememberExpansion<T extends StatefulWidget> on State<T> {
  Object get expansionId;
  bool? expansionOverride;
  MessageExpansionScope? _scope;
  Object? _key;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scope = context
        .dependOnInheritedWidgetOfExactType<MessageExpansionScope>();
    _restore();
  }

  @override
  void didUpdateWidget(covariant T oldWidget) {
    super.didUpdateWidget(oldWidget);
    _restore();
  }

  void _restore() {
    final key = (_scope?.rowId, widget.runtimeType, expansionId);
    if (_key == key) return;
    _key = key;
    expansionOverride = _scope?.memory.read(key);
  }

  void rememberExpansion(bool value) {
    _scope?.memory.write(_key!, value);
    setState(() => expansionOverride = value);
  }
}
