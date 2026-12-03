import 'dart:async';

/// One-shot cancellation shared by the caller and any pending requests.
final class McpCancellationToken {
  final _events = StreamController<void>.broadcast(sync: true);

  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  Stream<void> get onCancel => _events.stream;

  void cancel() {
    if (isCancelled) return;
    _cancelled = true;
    _events.add(null);
    unawaited(_events.close());
  }
}
