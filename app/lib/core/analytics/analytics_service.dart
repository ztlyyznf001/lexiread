import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../db/app_database.dart';
import '../db/models.dart';
import '../network/network_state.dart';
import 'analytics_rules.dart';
import 'analytics_schema.dart';

class BatchUploadResult {
  const BatchUploadResult({
    required this.success,
    required this.attemptedCount,
    required this.acceptedCount,
    required this.duplicateCount,
    required this.latencyMs,
    required this.timestamp,
    required this.transportLabel,
    this.errorMessage,
  });

  final bool success;
  final int attemptedCount;
  final int acceptedCount;
  final int duplicateCount;
  final int latencyMs;
  final DateTime timestamp;
  final String transportLabel;
  final String? errorMessage;
}

class AnalyticsQueueStats {
  const AnalyticsQueueStats({
    this.pendingCount = 0,
    this.sentCount = 0,
    this.failedCount = 0,
    this.recentEvents = const [],
    this.lastBatchResult,
    this.sessionId = '',
    this.deviceId = '',
    this.nextRetryAtMs,
  });

  final int pendingCount;
  final int sentCount;
  final int failedCount;
  final List<AnalyticsEventRecord> recentEvents;
  final BatchUploadResult? lastBatchResult;
  final String sessionId;
  final String deviceId;
  final int? nextRetryAtMs;
}

/// Abstract batch transport supporting both local Mock simulation and optional Node server.
abstract class AnalyticsTransport {
  Future<BatchUploadResult> uploadBatch(List<AnalyticsEventRecord> events);
}

class AdaptiveAnalyticsTransport implements AnalyticsTransport {
  AdaptiveAnalyticsTransport({
    required NetworkConfigState Function() readNetwork,
    http.Client? httpClient,
  }) : _readNetwork = readNetwork,
       _http = httpClient ?? http.Client();

  final NetworkConfigState Function() _readNetwork;
  final http.Client _http;
  final Set<String> _mockServerSeenIds = {};

  @override
  Future<BatchUploadResult> uploadBatch(
    List<AnalyticsEventRecord> events,
  ) async {
    final net = _readNetwork();
    final sw = Stopwatch()..start();

    if (net.isOffline) {
      sw.stop();
      return BatchUploadResult(
        success: false,
        attemptedCount: events.length,
        acceptedCount: 0,
        duplicateCount: 0,
        latencyMs: sw.elapsedMilliseconds,
        timestamp: DateTime.now(),
        transportLabel: 'offline',
        errorMessage: 'Network offline — events cached locally in SQLite',
      );
    }

    if (net.simulateServerFailure) {
      await Future<void>.delayed(const Duration(milliseconds: 120));
      sw.stop();
      return BatchUploadResult(
        success: false,
        attemptedCount: events.length,
        acceptedCount: 0,
        duplicateCount: 0,
        latencyMs: sw.elapsedMilliseconds,
        timestamp: DateTime.now(),
        transportLabel: net.transportMode.key,
        errorMessage: 'HTTP 503 Simulated Collector Outage (Backoff active)',
      );
    }

    if (net.transportMode == SyncTransportMode.localServer) {
      try {
        final resp = await _http
            .post(
              Uri.parse('${net.serverBaseUrl}/api/analytics/batch'),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({
                'events': events.map((e) => e.toUploadJson()).toList(),
              }),
            )
            .timeout(const Duration(seconds: 5));
        sw.stop();
        if (resp.statusCode >= 200 && resp.statusCode < 300) {
          final body = jsonDecode(resp.body) as Map<String, dynamic>;
          return BatchUploadResult(
            success: true,
            attemptedCount: events.length,
            acceptedCount: (body['accepted'] as int?) ?? events.length,
            duplicateCount: (body['duplicates'] as int?) ?? 0,
            latencyMs: sw.elapsedMilliseconds,
            timestamp: DateTime.now(),
            transportLabel: 'local_server',
          );
        }
        return BatchUploadResult(
          success: false,
          attemptedCount: events.length,
          acceptedCount: 0,
          duplicateCount: 0,
          latencyMs: sw.elapsedMilliseconds,
          timestamp: DateTime.now(),
          transportLabel: 'local_server',
          errorMessage: 'HTTP ${resp.statusCode}: ${resp.body}',
        );
      } catch (e) {
        sw.stop();
        return BatchUploadResult(
          success: false,
          attemptedCount: events.length,
          acceptedCount: 0,
          duplicateCount: 0,
          latencyMs: sw.elapsedMilliseconds,
          timestamp: DateTime.now(),
          transportLabel: 'local_server',
          errorMessage: 'Server unreachable: $e',
        );
      }
    }

    // Default Mock collector with idempotent `event_id` deduplication
    await Future<void>.delayed(const Duration(milliseconds: 90));
    int accepted = 0;
    int duplicates = 0;
    for (final evt in events) {
      if (_mockServerSeenIds.add(evt.eventId)) {
        accepted++;
      } else {
        duplicates++;
      }
    }
    sw.stop();
    return BatchUploadResult(
      success: true,
      attemptedCount: events.length,
      acceptedCount: accepted,
      duplicateCount: duplicates,
      latencyMs: sw.elapsedMilliseconds,
      timestamp: DateTime.now(),
      transportLabel: 'mock_collector',
    );
  }
}

/// High-throughput Offline-first Analytics SDK:
/// - Strict schema validation
/// - O(1) in-memory write-ahead buffer + coalesced single-transaction SQLite batch commits
/// - O(1) incremental counters (avoids 3x SQLite queries + 50x JSON decodes per `track()`)
/// - Batch upload at >= 10 events or every 15s + cold-start / reconnect backfill
/// - Exponential backoff (2s..32s with ±20% jitter, max 5 retries)
class AnalyticsService extends ChangeNotifier {
  AnalyticsService({
    required AppDatabase db,
    required SharedPreferences prefs,
    required NetworkConfigState Function() readNetwork,
    required AnalyticsTransport transport,
    this.batchSize = 10,
    this.flushInterval = const Duration(seconds: 15),
    this.backoffPolicy = const RetryBackoffPolicy(),
    this.appVersion = '1.0.0+1',
    bool startPeriodicTimer = true,
  }) : _db = db,
       _prefs = prefs,
       _readNetwork = readNetwork,
       _transport = transport {
    _deviceId = _loadOrCreateDeviceId();
    _sessionSplitter = SessionSplitter();
    _cachedStats = AnalyticsQueueStats(
      sessionId: _sessionSplitter.sessionId,
      deviceId: _deviceId,
    );
    if (startPeriodicTimer) {
      _periodicTimer = Timer.periodic(flushInterval, (_) {
        unawaited(flushBatch());
      });
    }
  }

  static const _kDeviceIdKey = 'lexi_analytics_device_id';
  static const _kWriteBufferThreshold = 25;
  static const _kMaxRecentCache = 50;
  static const _kMaxSeenIds = 4096;

  final AppDatabase _db;
  final SharedPreferences _prefs;
  final NetworkConfigState Function() _readNetwork;
  final AnalyticsTransport _transport;
  final int batchSize;
  final Duration flushInterval;
  final RetryBackoffPolicy backoffPolicy;
  final String appVersion;

  final _uuid = const Uuid();
  late final String _deviceId;
  late final SessionSplitter _sessionSplitter;

  // Coalesced write-behind buffer & O(1) stats cache
  final List<AnalyticsEventRecord> _writeBuffer = [];
  final LinkedHashSet<String> _recentEventIds = LinkedHashSet<String>();
  final List<AnalyticsEventRecord> _recentCache = [];
  Timer? _writeFlushTimer;
  Future<void>? _activeWriteFlush;

  int _pendingCount = 0;
  int _sentCount = 0;
  int _failedCount = 0;
  int? _nextRetryAtMs;
  bool _statsInitializedFromDb = false;

  String _userId = 'anonymous';
  bool _isFlushing = false;
  bool _disposed = false;
  Timer? _periodicTimer;
  Timer? _retryTimer;

  BatchUploadResult? _lastBatchResult;
  AnalyticsQueueStats _cachedStats = const AnalyticsQueueStats();

  String get deviceId => _deviceId;
  String get sessionId => _sessionSplitter.sessionId;
  AnalyticsQueueStats get stats => _cachedStats;
  BatchUploadResult? get lastBatchResult => _lastBatchResult;

  String _loadOrCreateDeviceId() {
    final existing = _prefs.getString(_kDeviceIdKey);
    if (existing != null && existing.isNotEmpty) return existing;
    final generated = 'dev_${_uuid.v4().substring(0, 12)}';
    unawaited(_prefs.setString(_kDeviceIdKey, generated));
    return generated;
  }

  String get _platformName {
    if (kIsWeb) return 'web';
    if (Platform.isIOS) return 'ios';
    if (Platform.isAndroid) return 'android';
    if (Platform.isMacOS) return 'macos';
    if (Platform.operatingSystem == 'ohos') return 'ohos';
    return 'other';
  }

  void setUserId(String? userId) {
    final next = (userId == null || userId.isEmpty) ? 'anonymous' : userId;
    if (next != _userId) {
      _userId = next;
      _sessionSplitter.onUserSwitched(DateTime.now());
      _publishCachedStats();
    }
  }

  void onAppBackgrounded() {
    _sessionSplitter.onBackgrounded(DateTime.now());
    unawaited(
      flushWriteBuffer().then((_) => flushBatch(forceIgnoreBackoff: false)),
    );
  }

  void onAppForegrounded() {
    final rotated = _sessionSplitter.onForegrounded(DateTime.now());
    if (rotated) {
      unawaited(
        track(AnalyticsEventName.appOpen, {
          'launch_type': 'warm',
          'restored_session': false,
        }),
      );
    }
    unawaited(flushBatch());
  }

  /// Tracks an event in O(1) non-blocking time:
  /// validates schema, deduplicates `event_id` in RAM, appends to the coalesced
  /// write buffer, and flushes to SQLite in a single WAL transaction.
  Future<AnalyticsEventRecord> track(
    AnalyticsEventName event,
    Map<String, dynamic> payload, {
    String? customEventId,
    DateTime? timestamp,
  }) async {
    final validationErrors = AnalyticsSchemaRegistry.validate(event, payload);
    assert(validationErrors.isEmpty, validationErrors.join('; '));

    final now = timestamp ?? DateTime.now();
    final net = _readNetwork();
    final eventId = customEventId ?? 'evt_${_uuid.v4()}';
    final record = AnalyticsEventRecord(
      eventId: eventId,
      eventName: event.wireName,
      userId: _userId,
      deviceId: _deviceId,
      sessionId: _sessionSplitter.sessionId,
      appVersion: appVersion,
      platform: _platformName,
      networkType: net.effectiveNetworkType,
      ts: now.millisecondsSinceEpoch,
      payload: payload,
      status: 'pending',
      retryCount: 0,
      nextRetryAt: 0,
      createdAt: now.millisecondsSinceEpoch,
    );

    if (_disposed) return record;

    // Fast O(1) memory dedup (SQLite PRIMARY KEY enforces durable dedup too)
    if (!_recentEventIds.add(eventId)) {
      return record;
    }
    if (_recentEventIds.length > _kMaxSeenIds) {
      _recentEventIds.remove(_recentEventIds.first);
    }

    _writeBuffer.add(record);
    _pendingCount++;
    _recentCache.insert(0, record);
    if (_recentCache.length > _kMaxRecentCache) {
      _recentCache.removeLast();
    }
    _db.bumpRevision();
    _publishCachedStats();

    if (_writeBuffer.length >= _kWriteBufferThreshold) {
      unawaited(flushWriteBuffer());
    } else {
      _writeFlushTimer ??= Timer(const Duration(milliseconds: 120), () {
        _writeFlushTimer = null;
        unawaited(flushWriteBuffer());
      });
    }

    if (_pendingCount >= batchSize && !net.isOffline) {
      unawaited(flushBatch());
    }

    return record;
  }

  /// Commits all buffered analytics events in a single atomic SQLite batch transaction.
  Future<void> flushWriteBuffer() async {
    _writeFlushTimer?.cancel();
    _writeFlushTimer = null;

    if (_activeWriteFlush != null) {
      await _activeWriteFlush;
    }
    if (_writeBuffer.isEmpty || _disposed) return;

    final pending = List<AnalyticsEventRecord>.of(_writeBuffer);
    _writeBuffer.clear();

    final completer = Completer<void>();
    _activeWriteFlush = completer.future;

    try {
      final db = await _db.database;
      if (_disposed || !db.isOpen) return;
      await db.transaction((txn) async {
        final batch = txn.batch();
        for (final rec in pending) {
          batch.insert(
            'analytics_events',
            rec.toDb(),
            conflictAlgorithm: ConflictAlgorithm.ignore,
          );
        }
        await batch.commit(noResult: true);
      });
      _db.bumpRevision();
    } finally {
      completer.complete();
      _activeWriteFlush = null;
    }
  }

  /// Cold-start backfill: resets any interrupted `sending` rows, enforces queue
  /// retention limits (30d sent TTL & FIFO maxPending cap), and flushes pending queue.
  Future<void> flushOnColdStart() async {
    await flushWriteBuffer();
    final db = await _db.database;
    if (_disposed || !db.isOpen) return;
    await db.update('analytics_events', {
      'status': 'pending',
    }, where: "status = 'sending'");
    await pruneQueue();
    await refreshStats();
    await flushBatch(forceIgnoreBackoff: true);
  }

  /// Bounds local SQLite storage growth:
  /// 1. Deletes `sent` events older than [sentRetention] (default 30 days).
  /// 2. If `pending` queue exceeds [maxPending] (default 5,000), FIFO-evicts the
  ///    oldest excess records so offline users never hit unbounded disk growth.
  Future<({int prunedSent, int prunedPending})> pruneQueue({
    int maxPending = 5000,
    Duration sentRetention = const Duration(days: 30),
    DateTime? nowOverride,
  }) async {
    await flushWriteBuffer();
    final db = await _db.database;
    if (_disposed || !db.isOpen) {
      return (prunedSent: 0, prunedPending: 0);
    }

    final nowMs = (nowOverride ?? DateTime.now()).millisecondsSinceEpoch;
    final cutoffMs = nowMs - sentRetention.inMilliseconds;

    final prunedSent = await db.delete(
      'analytics_events',
      where: "status = 'sent' AND created_at < ?",
      whereArgs: [cutoffMs],
    );

    int prunedPending = 0;
    final cntRows = await db.rawQuery(
      "SELECT COUNT(*) AS cnt FROM analytics_events WHERE status = 'pending'",
    );
    final pendingCnt = (cntRows.first['cnt'] as int?) ?? 0;
    if (pendingCnt > maxPending) {
      final overflow = pendingCnt - maxPending;
      prunedPending = await db.rawDelete(
        '''
        DELETE FROM analytics_events
        WHERE event_id IN (
          SELECT event_id FROM analytics_events
          WHERE status = 'pending'
          ORDER BY ts ASC
          LIMIT ?
        )
        ''',
        [overflow],
      );
    }

    if (prunedSent > 0 || prunedPending > 0) {
      _db.bumpRevision();
      await refreshStats();
    }
    return (prunedSent: prunedSent, prunedPending: prunedPending);
  }

  /// Retries dead-letter `failed` events manually from the Debug Panel.
  Future<void> retryFailedEvents() async {
    await flushWriteBuffer();
    final db = await _db.database;
    if (_disposed || !db.isOpen) return;
    await db.update('analytics_events', {
      'status': 'pending',
      'retry_count': 0,
      'next_retry_at': 0,
      'last_error': null,
    }, where: "status = 'failed'");
    await refreshStats();
    await flushBatch(forceIgnoreBackoff: true);
  }

  /// Uploads up to [batchSize] eligible pending events with exponential backoff.
  Future<BatchUploadResult?> flushBatch({
    bool forceIgnoreBackoff = false,
    DateTime? nowOverride,
  }) async {
    if (_isFlushing || _disposed) return null;
    _isFlushing = true;

    try {
      await flushWriteBuffer();
      final db = await _db.database;
      if (_disposed || !db.isOpen) return null;

      final nowMs = (nowOverride ?? DateTime.now()).millisecondsSinceEpoch;
      final rows = await db.query(
        'analytics_events',
        where: forceIgnoreBackoff
            ? "status = 'pending'"
            : "status = 'pending' AND next_retry_at <= ?",
        whereArgs: forceIgnoreBackoff ? null : [nowMs],
        orderBy: 'ts ASC',
        limit: batchSize,
      );

      if (rows.isEmpty) {
        if (!_statsInitializedFromDb) {
          await refreshStats();
        }
        return null;
      }

      final events = rows.map(AnalyticsEventRecord.fromDb).toList();
      final ids = events.map((e) => e.eventId).toList();
      final placeholders = List.filled(ids.length, '?').join(',');

      await db.rawUpdate(
        "UPDATE analytics_events SET status = 'sending' WHERE event_id IN ($placeholders)",
        ids,
      );

      final result = await _transport.uploadBatch(events);
      if (_disposed || !db.isOpen) return null;
      _lastBatchResult = result;

      if (result.success) {
        await db.rawUpdate(
          "UPDATE analytics_events SET status = 'sent', last_error = NULL WHERE event_id IN ($placeholders)",
          ids,
        );
      } else {
        final isOffline = _readNetwork().isOffline;
        int? soonestRetryMs;
        await db.transaction((txn) async {
          for (final evt in events) {
            if (isOffline) {
              await txn.update(
                'analytics_events',
                {'status': 'pending', 'last_error': result.errorMessage},
                where: 'event_id = ?',
                whereArgs: [evt.eventId],
              );
            } else {
              final nextRetryCount = evt.retryCount + 1;
              if (nextRetryCount > backoffPolicy.maxRetries) {
                await txn.update(
                  'analytics_events',
                  {
                    'status': 'failed',
                    'retry_count': nextRetryCount,
                    'last_error': result.errorMessage,
                  },
                  where: 'event_id = ?',
                  whereArgs: [evt.eventId],
                );
              } else {
                final delay = backoffPolicy.computeDelay(nextRetryCount);
                final retryAt = nowMs + delay.inMilliseconds;
                if (soonestRetryMs == null || retryAt < soonestRetryMs!) {
                  soonestRetryMs = retryAt;
                }
                await txn.update(
                  'analytics_events',
                  {
                    'status': 'pending',
                    'retry_count': nextRetryCount,
                    'next_retry_at': retryAt,
                    'last_error': result.errorMessage,
                  },
                  where: 'event_id = ?',
                  whereArgs: [evt.eventId],
                );
              }
            }
          }
        });

        if (soonestRetryMs != null && !isOffline) {
          final waitMs = (soonestRetryMs! - nowMs).clamp(500, 35000);
          _retryTimer?.cancel();
          _retryTimer = Timer(Duration(milliseconds: waitMs), () {
            unawaited(flushBatch());
          });
        }
      }

      await refreshStats();
      return result;
    } finally {
      _isFlushing = false;
    }
  }

  /// Full SQLite reconciliation for the Debug Panel & post-batch refresh.
  Future<void> refreshStats() async {
    if (_disposed) return;
    await flushWriteBuffer();
    final db = await _db.database;
    if (_disposed || !db.isOpen) return;

    // Single-pass summary + recent rows in parallel
    final results = await Future.wait<List<Map<String, Object?>>>([
      db.rawQuery('''
        SELECT
          SUM(CASE WHEN status IN ('pending', 'sending') THEN 1 ELSE 0 END) AS pending_cnt,
          SUM(CASE WHEN status = 'sent' THEN 1 ELSE 0 END) AS sent_cnt,
          SUM(CASE WHEN status = 'failed' THEN 1 ELSE 0 END) AS failed_cnt,
          MIN(CASE WHEN status = 'pending' AND next_retry_at > 0 THEN next_retry_at ELSE NULL END) AS next_at
        FROM analytics_events
      '''),
      db.query('analytics_events', orderBy: 'ts DESC', limit: _kMaxRecentCache),
    ]);

    if (_disposed) return;
    final summary = results[0].first;
    _pendingCount = (summary['pending_cnt'] as int?) ?? 0;
    _sentCount = (summary['sent_cnt'] as int?) ?? 0;
    _failedCount = (summary['failed_cnt'] as int?) ?? 0;
    _nextRetryAtMs = summary['next_at'] as int?;
    _statsInitializedFromDb = true;

    _recentCache
      ..clear()
      ..addAll(results[1].map(AnalyticsEventRecord.fromDb));

    _publishCachedStats();
  }

  void _publishCachedStats() {
    if (_disposed) return;
    _cachedStats = AnalyticsQueueStats(
      pendingCount: _pendingCount,
      sentCount: _sentCount,
      failedCount: _failedCount,
      recentEvents: List<AnalyticsEventRecord>.unmodifiable(_recentCache),
      lastBatchResult: _lastBatchResult,
      sessionId: _sessionSplitter.sessionId,
      deviceId: _deviceId,
      nextRetryAtMs: _nextRetryAtMs,
    );
    if (hasListeners) {
      notifyListeners();
    }
  }

  Future<void> _persistRemainingOnDispose(
    List<AnalyticsEventRecord> remaining,
  ) async {
    if (remaining.isEmpty) return;
    try {
      final db = await _db.database;
      if (!db.isOpen) return;
      await db.transaction((txn) async {
        final batch = txn.batch();
        for (final rec in remaining) {
          batch.insert(
            'analytics_events',
            rec.toDb(),
            conflictAlgorithm: ConflictAlgorithm.ignore,
          );
        }
        await batch.commit(noResult: true);
      });
    } catch (_) {
      // Database may already be closed during test/app teardown.
    }
  }

  @override
  void dispose() {
    final remaining = _writeBuffer.isEmpty
        ? const <AnalyticsEventRecord>[]
        : List<AnalyticsEventRecord>.of(_writeBuffer);
    _writeBuffer.clear();
    _disposed = true;
    _writeFlushTimer?.cancel();
    _periodicTimer?.cancel();
    _retryTimer?.cancel();
    if (remaining.isNotEmpty) {
      unawaited(_persistRemainingOnDispose(remaining));
    }
    super.dispose();
  }
}
