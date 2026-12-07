import 'dart:math' as math;

import 'package:uuid/uuid.dart';

/// 1. Session Split Rule:
/// Starts a new session on cold start, user switch, or when returning to
/// foreground after spending > [backgroundThreshold] (default 30s) in background.
class SessionSplitter {
  SessionSplitter({
    this.backgroundThreshold = const Duration(seconds: 30),
    String Function()? idGenerator,
    DateTime? initialTime,
  }) : _idGen =
           idGenerator ?? (() => 'ses_${const Uuid().v4().substring(0, 12)}') {
    _sessionId = _idGen();
    _sessionStartedAt = initialTime ?? DateTime.now();
  }

  final Duration backgroundThreshold;
  final String Function() _idGen;

  late String _sessionId;
  late DateTime _sessionStartedAt;
  DateTime? _backgroundedAt;

  String get sessionId => _sessionId;
  DateTime get sessionStartedAt => _sessionStartedAt;

  void onBackgrounded(DateTime now) {
    _backgroundedAt ??= now;
  }

  /// Returns true if a new session was generated due to background timeout.
  bool onForegrounded(DateTime now) {
    final bgAt = _backgroundedAt;
    _backgroundedAt = null;
    if (bgAt == null) return false;
    if (now.difference(bgAt) > backgroundThreshold) {
      _sessionId = _idGen();
      _sessionStartedAt = now;
      return true;
    }
    return false;
  }

  void onUserSwitched(DateTime now) {
    _backgroundedAt = null;
    _sessionId = _idGen();
    _sessionStartedAt = now;
  }
}

/// 2. Effective Reading Duration Rule:
/// Counts active reading time ONLY while:
/// - App is in foreground & article screen is visible
/// - Time since last user touch/scroll interaction is within [idleTimeout] (60s)
/// - Emits a valid reading duration record only when accumulated dwell >= [minValidDwell] (3s)
class ReadingDwellMeter {
  ReadingDwellMeter({
    this.minValidDwell = const Duration(seconds: 3),
    this.idleTimeout = const Duration(seconds: 60),
  });

  final Duration minValidDwell;
  final Duration idleTimeout;

  bool _isActive = false;
  DateTime? _segmentStart;
  DateTime? _lastInteraction;
  int _accumulatedMs = 0;
  double _currentDepth = 0.0;
  double _maxScrollDepth = 0.0;

  double get currentDepth => _currentDepth;
  double get maxScrollDepth => _maxScrollDepth;
  int get accumulatedMs => _accumulatedMs;
  bool get isActive => _isActive;

  void start(DateTime now, {double initialDepth = 0.0}) {
    _isActive = true;
    _segmentStart = now;
    _lastInteraction = now;
    _currentDepth = initialDepth.clamp(0.0, 1.0);
    _maxScrollDepth = math.max(_maxScrollDepth, _currentDepth);
  }

  void onScroll(DateTime now, double depth) {
    final clamped = depth.clamp(0.0, 1.0);
    _currentDepth = clamped;
    if (clamped > _maxScrollDepth) {
      _maxScrollDepth = clamped;
    }
    onUserInteraction(now);
  }

  void onUserInteraction(DateTime now) {
    if (_isActive) {
      _closeCurrentSegment(now);
      _segmentStart = now;
      _lastInteraction = now;
    }
  }

  void pause(DateTime now) {
    if (!_isActive) return;
    _closeCurrentSegment(now);
    _isActive = false;
    _segmentStart = null;
  }

  void resume(DateTime now) {
    if (_isActive) return;
    _isActive = true;
    _segmentStart = now;
    _lastInteraction = now;
  }

  /// Flushes accumulated active dwell milliseconds if >= [minValidDwell].
  /// Returns 0 if below minimum dwell cutoff (e.g., accidental bounce < 3s).
  int flushValidDurationMs(DateTime now, {bool keepRunning = true}) {
    if (_isActive) {
      _closeCurrentSegment(now);
      if (keepRunning) {
        _segmentStart = now;
        _lastInteraction = now;
      } else {
        _isActive = false;
        _segmentStart = null;
      }
    }
    if (_accumulatedMs < minValidDwell.inMilliseconds) {
      final skipped = _accumulatedMs;
      if (!keepRunning) {
        _accumulatedMs = 0;
      }
      // Below 3s threshold: not yet eligible for reporting.
      return skipped >= minValidDwell.inMilliseconds ? skipped : 0;
    }
    final emitted = _accumulatedMs;
    _accumulatedMs = 0;
    return emitted;
  }

  void _closeCurrentSegment(DateTime now) {
    final start = _segmentStart;
    final lastAct = _lastInteraction;
    if (start == null || lastAct == null) return;
    // Cap effective reading window at `lastInteraction + idleTimeout` so leaving
    // the phone unlocked on a desk never inflates reading duration.
    final idleCutoff = lastAct.add(idleTimeout);
    final effectiveEnd = now.isBefore(idleCutoff) ? now : idleCutoff;
    final delta = effectiveEnd.difference(start).inMilliseconds;
    if (delta > 0) {
      _accumulatedMs += delta;
    }
  }
}

/// 3. Effective List Impression Rule:
/// Triggers `article_list_expose` when a card remains >= [minVisibleRatio] (50%)
/// visible inside the viewport for >= [minDwell] (500ms). Deduplicates per
/// `(listSessionId, articleId)`.
class ImpressionCandidate {
  ImpressionCandidate({
    required this.articleId,
    required this.firstVisibleAt,
    required this.maxVisibleRatio,
  });

  final String articleId;
  final DateTime firstVisibleAt;
  double maxVisibleRatio;
}

class ImpressionResult {
  const ImpressionResult({
    required this.articleId,
    required this.visibleRatio,
    required this.dwellMs,
  });

  final String articleId;
  final double visibleRatio;
  final int dwellMs;
}

class ImpressionEvaluator {
  ImpressionEvaluator({
    this.minVisibleRatio = 0.50,
    this.minDwell = const Duration(milliseconds: 500),
  });

  final double minVisibleRatio;
  final Duration minDwell;

  final Set<String> _exposedKeys = {};
  final Map<String, ImpressionCandidate> _inFlight = {};

  void resetSession(String listSessionId) {
    _exposedKeys.removeWhere((k) => k.startsWith('$listSessionId::'));
    _inFlight.removeWhere((k, _) => k.startsWith('$listSessionId::'));
  }

  /// Updates the visibility fraction of a card at [now].
  /// Returns an [ImpressionResult] the moment it qualifies for effective exposure.
  ImpressionResult? updateVisibility({
    required String listSessionId,
    required String articleId,
    required double visibleRatio,
    required DateTime now,
  }) {
    final key = '$listSessionId::$articleId';
    if (_exposedKeys.contains(key)) return null;

    if (visibleRatio < minVisibleRatio) {
      _inFlight.remove(key);
      return null;
    }

    final existing = _inFlight[key];
    if (existing == null) {
      _inFlight[key] = ImpressionCandidate(
        articleId: articleId,
        firstVisibleAt: now,
        maxVisibleRatio: visibleRatio,
      );
      return null;
    }

    if (visibleRatio > existing.maxVisibleRatio) {
      existing.maxVisibleRatio = visibleRatio;
    }

    final dwellMs = now.difference(existing.firstVisibleAt).inMilliseconds;
    if (dwellMs >= minDwell.inMilliseconds) {
      _inFlight.remove(key);
      _exposedKeys.add(key);
      return ImpressionResult(
        articleId: articleId,
        visibleRatio: double.parse(existing.maxVisibleRatio.toStringAsFixed(2)),
        dwellMs: dwellMs,
      );
    }
    return null;
  }

  bool isAlreadyExposed(String listSessionId, String articleId) {
    return _exposedKeys.contains('$listSessionId::$articleId');
  }
}

/// Exponential backoff with bounded jitter: 2s -> 4s -> 8s -> 16s -> 32s (±20%).
class RetryBackoffPolicy {
  const RetryBackoffPolicy({
    this.baseDelaySeconds = 2,
    this.maxDelaySeconds = 32,
    this.maxRetries = 5,
    this.jitterFactor = 0.2,
  });

  final int baseDelaySeconds;
  final int maxDelaySeconds;
  final int maxRetries;
  final double jitterFactor;

  Duration computeDelay(int retryAttempt, {math.Random? random}) {
    final exp = math.pow(2, math.max(0, retryAttempt - 1)).toInt();
    final rawSec = math.min(maxDelaySeconds, baseDelaySeconds * exp);
    final rng = random ?? math.Random();
    // Apply symmetric ±jitterFactor variance to prevent thundering herds.
    final jitter = 1.0 + ((rng.nextDouble() * 2 - 1) * jitterFactor);
    final ms = math.max(500, (rawSec * 1000 * jitter).round());
    return Duration(milliseconds: ms);
  }
}
