import 'dart:async';
import 'dart:collection' show ListQueue;

import 'models/perf_models.dart';

/// The UI thread went unresponsive for a while.
class Stall {
  const Stall({
    required this.startUs,
    required this.durationMs,
    required this.scene,
  });

  /// On the engine clock.
  final int startUs;
  final double durationMs;
  final String scene;

  int get endUs => startUs + (durationMs * 1000).round();
}

/// Notices when the UI thread stops responding, by checking how late a steady
/// heartbeat fires.
///
/// Frame timings only see work done inside a frame. Decoding a big JSON or
/// parsing a file between frames freezes input just the same and would
/// otherwise leave no trace.
class StallDetector {
  StallDetector({required this.clock, required this.sceneAt});

  static const Duration _interval = Duration(milliseconds: 100);
  static const double _minStallMs = 100;
  static const int _capacity = 200;

  final int Function() clock;
  final String Function(int us) sceneAt;

  final ListQueue<Stall> _stalls = ListQueue();
  Timer? _timer;
  int _lastUs = 0;

  Iterable<Stall> get stalls => _stalls;

  void start() {
    _timer?.cancel();
    _lastUs = clock();
    _timer = Timer.periodic(_interval, (_) => beat());
  }

  /// Also called while the app is in the background, where the system freezes
  /// the process and a late heartbeat means nothing.
  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  void clear() {
    _stalls.clear();
    _lastUs = clock();
  }

  void beat() {
    final now = clock();
    final dueUs = _lastUs + _interval.inMicroseconds;
    _lastUs = now;
    final lateMs = (now - dueUs) / 1000;
    if (lateMs < _minStallMs) return;
    _stalls.addLast(
      Stall(startUs: dueUs, durationMs: lateMs, scene: sceneAt(dueUs)),
    );
    if (_stalls.length > _capacity) _stalls.removeFirst();
  }
}

extension StallJson on Stall {
  Map<String, dynamic> toJson(int Function(int us) toSessionMs) => {
    'atSec': round1(toSessionMs(startUs) / 1000),
    'durationMs': round1(durationMs),
    'scene': scene,
  };
}
