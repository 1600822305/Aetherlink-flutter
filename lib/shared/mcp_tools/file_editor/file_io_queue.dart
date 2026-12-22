import 'dart:async';
import 'dart:collection';

/// 一份队列由所有话题、子代理、批量调用共享，避免嵌套并发放大。
class FileIoQueue {
  FileIoQueue(this._available) : assert(_available > 0);
  int _available;
  final _waiting = Queue<Completer<void>>();

  Future<T> run<T>(Future<T> Function() task) async {
    if (_available == 0) {
      final ticket = Completer<void>();
      _waiting.addLast(ticket);
      await ticket.future;
    } else {
      _available--;
    }
    try {
      return await task();
    } finally {
      if (_waiting.isEmpty) {
        _available++;
      } else {
        _waiting.removeFirst().complete();
      }
    }
  }
}
