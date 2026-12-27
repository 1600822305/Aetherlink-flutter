import 'dart:io' show ProcessInfo;
import 'dart:math' as math;

import 'package:flutter/painting.dart' show PaintingBinding;

import 'models/perf_models.dart';

typedef MemorySample = ({int atMs, double rssMb, double imageMb});

/// Samples process memory (RSS) and Flutter's image cache.
class MemoryCollector {
  MemoryCollector({double Function()? readRssMb})
    : _readRssMb = readRssMb ?? _processRssMb;

  /// Keeps an hour of history.
  static const int _intervalMs = 5000;
  static const int _capacity = 720;

  final double Function() _readRssMb;
  final List<MemorySample> _samples = [];

  double rssMb = 0;
  double peakMb = 0;
  double imageMb = 0;
  double imageMaxMb = 0;
  int imageCount = 0;

  List<MemorySample> get samples => _samples;

  void reset() {
    _samples.clear();
    rssMb = peakMb = imageMb = imageMaxMb = 0;
    imageCount = 0;
  }

  void sample(int atMs) {
    rssMb = _readRssMb();
    peakMb = math.max(peakMb, rssMb);
    final cache = PaintingBinding.instance.imageCache;
    imageMb = cache.currentSizeBytes / (1024 * 1024);
    imageMaxMb = cache.maximumSizeBytes / (1024 * 1024);
    imageCount = cache.currentSize;
    if (rssMb <= 0) return;
    if (_samples.isNotEmpty && atMs - _samples.last.atMs < _intervalMs) return;
    _samples.add((atMs: atMs, rssMb: rssMb, imageMb: imageMb));
    if (_samples.length > _capacity) _samples.removeAt(0);
  }

  /// How far the low-water mark rose between the first and last quarter of the
  /// session. Memory saw-tooths as garbage is collected, so comparing single
  /// readings would mostly report noise. Null until there is enough history.
  ({double fromMb, double toMb})? get floorRise {
    if (_samples.length < 24) return null;
    final quarter = _samples.length ~/ 4;
    double low(Iterable<MemorySample> s) =>
        s.map((e) => e.rssMb).reduce(math.min);
    return (
      fromMb: low(_samples.take(quarter)),
      toMb: low(_samples.skip(_samples.length - quarter)),
    );
  }

  Map<String, dynamic> toJson() => {
    'rssMb': round1(rssMb),
    'peakMb': round1(peakMb),
    'imageCacheMb': round1(imageMb),
    'imageCacheMaxMb': round1(imageMaxMb),
    'imageCacheCount': imageCount,
    'samples': [
      for (final s in _samples)
        [s.atMs ~/ 1000, round1(s.rssMb), round1(s.imageMb)],
    ],
  };

  static double _processRssMb() {
    try {
      return ProcessInfo.currentRss / (1024 * 1024);
    } catch (_) {
      return 0;
    }
  }
}
