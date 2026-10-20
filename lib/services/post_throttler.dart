import 'dart:async';

/// Trailing-edge debounce for repeated network posts driven by sensor
/// samples.
///
/// The ESP32 pushes a reading every few seconds; posting `/monitor` /
/// `/fertilizer` for every sample hammers the backend with identical
/// payloads. [PostThrottler] guarantees at most one post per
/// [minInterval] and additionally skips anything whose payload signature
/// was just posted. When a call lands inside the interval, only the newest
/// payload runs — at the trailing edge.
class PostThrottler {
  PostThrottler({this.minInterval = const Duration(seconds: 5)});

  final Duration minInterval;

  DateTime _lastRun = DateTime.fromMillisecondsSinceEpoch(0);
  String? _lastSignature;
  String? _pendingSignature;
  FutureOr<void> Function()? _pendingTask;
  Timer? _timer;

  /// Runs [task] unless an identical [signature] was already sent.
  ///
  /// A call inside [minInterval] schedules (or refreshes) a trailing run and
  /// replaces any earlier pending payload, so the backend always receives
  /// the freshest data. The trailing run re-checks the signature, so a
  /// payload whose signature was meanwhile posted is dropped.
  void run(String signature, FutureOr<void> Function() task) {
    if (signature == _lastSignature) return;
    final elapsed = DateTime.now().difference(_lastRun);
    if (elapsed >= minInterval) {
      _runNow(signature, task);
      return;
    }
    _pendingSignature = signature;
    _pendingTask = task;
    _timer ??= Timer(minInterval - elapsed, _firePending);
  }

  void _firePending() {
    _timer = null;
    final signature = _pendingSignature;
    final task = _pendingTask;
    _pendingSignature = null;
    _pendingTask = null;
    if (signature == null || task == null || signature == _lastSignature) {
      return;
    }
    _runNow(signature, task);
  }

  void _runNow(String signature, FutureOr<void> Function() task) {
    _lastSignature = signature;
    _lastRun = DateTime.now();
    task();
  }

  /// Cancels a pending trailing run. Call from the screen's [dispose].
  void dispose() {
    _timer?.cancel();
    _timer = null;
    _pendingSignature = null;
    _pendingTask = null;
  }
}
