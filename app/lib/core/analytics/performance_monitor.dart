import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

class FrameMetricsSnapshot {
  const FrameMetricsSnapshot({
    this.sampleCount = 0,
    this.estimatedFps = 60.0,
    this.avgBuildMs = 0.0,
    this.p95BuildMs = 0.0,
    this.avgRasterMs = 0.0,
    this.p95RasterMs = 0.0,
    this.p95TotalMs = 0.0,
    this.jankRatePercent = 0.0,
    this.coldStartMs = 0,
  });

  final int sampleCount;
  final double estimatedFps;
  final double avgBuildMs;
  final double p95BuildMs;
  final double avgRasterMs;
  final double p95RasterMs;
  final double p95TotalMs;
  final double jankRatePercent;
  final int coldStartMs;
}

/// Real-time UI frame timing collector built on `SchedulerBinding.addTimingsCallback`.
/// Provides objective frame-budget evidence (Build / Raster P95 & Jank %) inside the Debug Panel.
class PerformanceMonitor extends ChangeNotifier {
  PerformanceMonitor({this.maxSamples = 180});

  final int maxSamples;
  final Queue<FrameTiming> _samples = Queue<FrameTiming>();
  bool _attached = false;
  int _coldStartMs = 0;
  DateTime _lastNotify = DateTime.fromMillisecondsSinceEpoch(0);
  FrameMetricsSnapshot _snapshot = const FrameMetricsSnapshot();

  FrameMetricsSnapshot get snapshot => _snapshot;

  void recordColdStartMs(int ms) {
    _coldStartMs = ms;
    _recompute();
    notifyListeners();
  }

  void attach() {
    if (_attached) return;
    _attached = true;
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
  }

  void _onTimings(List<FrameTiming> timings) {
    for (final t in timings) {
      _samples.addLast(t);
      while (_samples.length > maxSamples) {
        _samples.removeFirst();
      }
    }
    final now = DateTime.now();
    if (now.difference(_lastNotify).inMilliseconds >= 500) {
      _lastNotify = now;
      _recompute();
      notifyListeners();
    }
  }

  void _recompute() {
    if (_samples.isEmpty) {
      _snapshot = FrameMetricsSnapshot(coldStartMs: _coldStartMs);
      return;
    }

    final buildList = <double>[];
    final rasterList = <double>[];
    final totalList = <double>[];
    int jankCount = 0;

    for (final f in _samples) {
      final b = f.buildDuration.inMicroseconds / 1000.0;
      final r = f.rasterDuration.inMicroseconds / 1000.0;
      // Measure actual UI + Raster work against the 16.67ms (60Hz) frame budget,
      // excluding pipeline vsync scheduling wait included in `totalSpan`.
      final workMs = b + r;
      buildList.add(b);
      rasterList.add(r);
      totalList.add(workMs);
      if (b > 16.67 || r > 16.67 || workMs > 16.67) {
        jankCount++;
      }
    }

    buildList.sort();
    rasterList.sort();
    totalList.sort();

    final avgBuild = buildList.reduce((a, b) => a + b) / buildList.length;
    final avgRaster = rasterList.reduce((a, b) => a + b) / rasterList.length;
    final avgTotal = totalList.reduce((a, b) => a + b) / totalList.length;
    final estFps = avgTotal <= 16.67
        ? 60.0
        : math.max(1.0, math.min(60.0, 1000.0 / avgTotal));

    _snapshot = FrameMetricsSnapshot(
      sampleCount: _samples.length,
      estimatedFps: estFps,
      avgBuildMs: avgBuild,
      p95BuildMs: _percentile(buildList, 0.95),
      avgRasterMs: avgRaster,
      p95RasterMs: _percentile(rasterList, 0.95),
      p95TotalMs: _percentile(totalList, 0.95),
      jankRatePercent: (jankCount / _samples.length) * 100.0,
      coldStartMs: _coldStartMs,
    );
  }

  double _percentile(List<double> sorted, double p) {
    if (sorted.isEmpty) return 0.0;
    final idx = ((sorted.length - 1) * p).round().clamp(0, sorted.length - 1);
    return sorted[idx];
  }

  @override
  void dispose() {
    if (_attached) {
      SchedulerBinding.instance.removeTimingsCallback(_onTimings);
      _attached = false;
    }
    super.dispose();
  }
}
