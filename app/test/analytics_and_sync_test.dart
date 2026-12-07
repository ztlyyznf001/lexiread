import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lexiread/core/analytics/analytics_rules.dart';
import 'package:lexiread/core/analytics/analytics_schema.dart';
import 'package:lexiread/core/analytics/analytics_service.dart';
import 'package:lexiread/core/db/app_database.dart';
import 'package:lexiread/core/db/models.dart';
import 'package:lexiread/core/network/network_state.dart';
import 'package:lexiread/core/sync/conflict_resolver.dart';
import 'package:lexiread/features/auth/token_service.dart';
import 'package:lexiread/features/vocabulary/dictionary_service.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _StubTransport implements AnalyticsTransport {
  bool shouldFail = false;
  int uploadCalls = 0;
  final Set<String> seenIds = {};

  @override
  Future<BatchUploadResult> uploadBatch(
    List<AnalyticsEventRecord> events,
  ) async {
    uploadCalls++;
    if (shouldFail) {
      return BatchUploadResult(
        success: false,
        attemptedCount: events.length,
        acceptedCount: 0,
        duplicateCount: 0,
        latencyMs: 5,
        timestamp: DateTime.now(),
        transportLabel: 'stub',
        errorMessage: 'HTTP 503',
      );
    }
    int accepted = 0;
    int dupes = 0;
    for (final e in events) {
      if (seenIds.add(e.eventId)) {
        accepted++;
      } else {
        dupes++;
      }
    }
    return BatchUploadResult(
      success: true,
      attemptedCount: events.length,
      acceptedCount: accepted,
      duplicateCount: dupes,
      latencyMs: 5,
      timestamp: DateTime.now(),
      transportLabel: 'stub',
    );
  }
}

void main() {
  sqfliteFfiInit();

  group('TokenService (Offline Mock JWT)', () {
    test(
      'issues and verifies HMAC-SHA256 token and rejects tampered/expired tokens',
      () {
        final now = DateTime(2026, 12, 7, 10, 0);
        final issued = TokenService.issueMockJwt(
          userId: 'u_01',
          email: 'reader@lexiread.app',
          displayName: 'Alex',
          now: now,
          ttl: const Duration(hours: 1),
        );

        final verified = TokenService.verifyToken(
          issued.token,
          now: now.add(const Duration(minutes: 30)),
        );
        expect(verified, isNotNull);
        expect(verified!.userId, 'u_01');

        // Tampered payload rejected
        final tampered =
            '${issued.token.substring(0, issued.token.length - 4)}AAAA';
        expect(TokenService.verifyToken(tampered, now: now), isNull);

        // Expired token rejected
        expect(
          TokenService.verifyToken(
            issued.token,
            now: now.add(const Duration(hours: 2)),
          ),
          isNull,
        );
      },
    );
  });

  group('Analytics Statistical Rules', () {
    test('SessionSplitter keeps session within 30s and rotates beyond 30s', () {
      int counter = 0;
      final t0 = DateTime(2026, 12, 7, 10, 0, 0);
      final splitter = SessionSplitter(
        idGenerator: () => 'ses_${++counter}',
        initialTime: t0,
      );
      expect(splitter.sessionId, 'ses_1');

      // Background 20s -> same session
      splitter.onBackgrounded(t0.add(const Duration(seconds: 10)));
      expect(
        splitter.onForegrounded(t0.add(const Duration(seconds: 30))),
        isFalse,
      );
      expect(splitter.sessionId, 'ses_1');

      // Background 45s -> rotated session
      splitter.onBackgrounded(t0.add(const Duration(seconds: 40)));
      expect(
        splitter.onForegrounded(t0.add(const Duration(seconds: 85))),
        isTrue,
      );
      expect(splitter.sessionId, 'ses_2');
    });

    test('ReadingDwellMeter filters <3s bounces and caps idle time at 60s', () {
      final t0 = DateTime(2026, 12, 7, 10, 0, 0);
      final meter = ReadingDwellMeter();
      meter.start(t0, initialDepth: 0.1);

      // Bounce after 2 seconds -> filtered to 0
      expect(
        meter.flushValidDurationMs(
          t0.add(const Duration(seconds: 2)),
          keepRunning: false,
        ),
        0,
      );

      // Read actively for 15s, then sit idle for 120s -> capped at 15 + 60 = 75s
      meter.start(t0, initialDepth: 0.2);
      meter.onScroll(t0.add(const Duration(seconds: 15)), 0.65);
      final emitted = meter.flushValidDurationMs(
        t0.add(const Duration(seconds: 135)),
        keepRunning: false,
      );
      expect(emitted, 75000);
      expect(meter.maxScrollDepth, closeTo(0.65, 0.001));
    });

    test(
      'ImpressionEvaluator requires >=50% area for >=500ms and deduplicates',
      () {
        final eval = ImpressionEvaluator();
        final t0 = DateTime(2026, 12, 7, 10, 0, 0);

        // Below 50% area -> never triggers
        expect(
          eval.updateVisibility(
            listSessionId: 'ls_1',
            articleId: 'art_1',
            visibleRatio: 0.42,
            now: t0,
          ),
          isNull,
        );

        // Enters >=50% at t0 + 100ms
        expect(
          eval.updateVisibility(
            listSessionId: 'ls_1',
            articleId: 'art_1',
            visibleRatio: 0.78,
            now: t0.add(const Duration(milliseconds: 100)),
          ),
          isNull,
        );

        // Still < 500ms dwell
        expect(
          eval.updateVisibility(
            listSessionId: 'ls_1',
            articleId: 'art_1',
            visibleRatio: 0.85,
            now: t0.add(const Duration(milliseconds: 450)),
          ),
          isNull,
        );

        // Hits >= 500ms dwell -> fires once
        final hit = eval.updateVisibility(
          listSessionId: 'ls_1',
          articleId: 'art_1',
          visibleRatio: 0.90,
          now: t0.add(const Duration(milliseconds: 650)),
        );
        expect(hit, isNotNull);
        expect(hit!.visibleRatio, 0.90);
        expect(hit.dwellMs, 550);

        // Subsequent ticks in same list session deduplicate cleanly
        expect(
          eval.updateVisibility(
            listSessionId: 'ls_1',
            articleId: 'art_1',
            visibleRatio: 0.95,
            now: t0.add(const Duration(seconds: 3)),
          ),
          isNull,
        );
      },
    );

    test('AnalyticsSchemaRegistry catches missing mandatory keys', () {
      final errors = AnalyticsSchemaRegistry.validate(
        AnalyticsEventName.articleOpen,
        {'article_id': 'art_1'},
      );
      expect(errors.length, greaterThanOrEqualTo(3));

      final ok =
          AnalyticsSchemaRegistry.validate(AnalyticsEventName.articleOpen, {
            'article_id': 'art_1',
            'category': 'tech',
            'difficulty': 'B2',
            'source': 'list',
            'is_offline_hit': true,
          });
      expect(ok, isEmpty);
    });
  });

  group('AnalyticsService SQLite Queue & Backoff', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('lexiread_analytics_');
      SharedPreferences.setMockInitialValues({});
    });

    tearDown(() async {
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'deduplicates event_id, caches offline, and backs off on server error',
      () async {
        final prefs = await SharedPreferences.getInstance();
        final appDb = AppDatabase(
          customDbPath: p.join(tempDir.path, 'analytics.db'),
          customFactory: databaseFactoryFfi,
        );
        var netState = const NetworkConfigState(simulatedAirplaneMode: true);
        final transport = _StubTransport();

        final service = AnalyticsService(
          db: appDb,
          prefs: prefs,
          readNetwork: () => netState,
          transport: transport,
          startPeriodicTimer: false,
        );

        // Duplicate event_id inserted twice -> only 1 row persisted
        await service.track(AnalyticsEventName.pageView, {
          'page_name': 'article_list',
        }, customEventId: 'evt_fixed_id');
        await service.track(AnalyticsEventName.pageView, {
          'page_name': 'article_list',
        }, customEventId: 'evt_fixed_id');
        expect(service.stats.pendingCount, 1);

        // Go online with failing collector -> schedules retry with retry_count = 1
        netState = const NetworkConfigState(simulatedAirplaneMode: false);
        transport.shouldFail = true;
        final failRes = await service.flushBatch(forceIgnoreBackoff: true);
        expect(failRes?.success, isFalse);
        expect(service.stats.pendingCount, 1);
        expect(service.stats.recentEvents.first.retryCount, 1);
        expect(service.stats.recentEvents.first.nextRetryAt, greaterThan(0));

        // Collector recovers -> forced flush marks event sent
        transport.shouldFail = false;
        final okRes = await service.flushBatch(forceIgnoreBackoff: true);
        expect(okRes?.success, isTrue);
        expect(okRes?.acceptedCount, 1);
        expect(service.stats.pendingCount, 0);
        expect(service.stats.sentCount, 1);

        service.dispose();
        await appDb.close();
      },
    );
  });

  group('ConflictResolver & DictionaryService', () {
    test(
      'ConflictResolver merges ReadingProgress monotonically without losing completion',
      () {
        const local = ReadingProgress(
          userId: 'u1',
          articleId: 'a1',
          progressPercent: 0.4,
          scrollOffset: 300,
          lastParagraphIndex: 2,
          isCompleted: false,
          totalReadSeconds: 180,
          version: 2,
          updatedAt: 2000,
        );
        const remote = ReadingProgress(
          userId: 'u1',
          articleId: 'a1',
          progressPercent: 1.0,
          scrollOffset: 900,
          lastParagraphIndex: 5,
          isCompleted: true,
          completedAt: 1500,
          totalReadSeconds: 320,
          version: 3,
          updatedAt: 1500,
        );

        final merged = ConflictResolver.mergeReadingProgress(
          local: local,
          remote: remote,
        );
        expect(merged.isCompleted, isTrue);
        expect(merged.progressPercent, 1.0);
        expect(merged.totalReadSeconds, 320);
        expect(merged.version, 4);
      },
    );

    test('DictionaryService lemmatizes inflected forms cleanly', () async {
      final dictJson = await File('assets/seed/dictionary.json').readAsString();
      final dict = DictionaryService();
      await dict.ensureLoaded(jsonOverride: dictJson);

      final exact = dict.lookup('pragmatic');
      expect(exact.isFromBundledDict, isTrue);
      expect(exact.matchedLemma, 'pragmatic');

      final inflected = dict.lookup('pipelines');
      expect(inflected.isFromBundledDict, isTrue);
      expect(inflected.matchedLemma, 'pipeline');

      final fallback = dict.lookup('quixotically');
      expect(fallback.isFromBundledDict, isFalse);
      expect(fallback.entry.partOfSpeech, 'adv.');
    });
  });
}
