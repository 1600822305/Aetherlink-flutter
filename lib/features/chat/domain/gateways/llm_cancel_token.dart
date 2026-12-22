import 'dart:async';

/// Cooperative cancellation signal for an in-flight [LlmGateway.streamChat].
///
/// Domain-pure (no dio): adapters bridge it to their transport's native
/// cancellation (e.g. dio's `CancelToken`) so cancelling actually aborts the
/// underlying HTTP request rather than just dropping the consumer. Calling
/// [cancel] completes [whenCancelled] and flips [isCancelled]; it is idempotent.
class LlmCancelToken {
  final Completer<void> _completer = Completer<void>();

  bool get isCancelled => _completer.isCompleted;

  Future<void> get whenCancelled => _completer.future;

  /// 准备步骤未必支持中断。停止后忽略迟到的结果，不再启动下一步。
  Future<T> waitFor<T>(Future<T> work) => Future.any<T>([
    work,
    whenCancelled.then<T>((_) => throw const GenerationCancelled()),
  ]);

  void cancel() {
    if (!_completer.isCompleted) _completer.complete();
  }
}

class GenerationCancelled implements Exception {
  const GenerationCancelled();
}
