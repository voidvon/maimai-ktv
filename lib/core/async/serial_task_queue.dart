import 'dart:async';

/// Executes tasks in submission order. Failure does not block later tasks.
/// Tasks must not await another task submitted to the same queue.
class SerialTaskQueue {
  Future<void> _tail = Future<void>.value();

  Future<T> run<T>(Future<T> Function() task) {
    final result = _tail.then((_) => task());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }
}
