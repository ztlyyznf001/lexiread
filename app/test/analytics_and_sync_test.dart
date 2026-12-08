import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lexiread/core/ai/ai_models.dart';
import 'package:lexiread/core/ai/ai_service.dart';
import 'package:lexiread/core/ai/glm_key_store.dart';
import 'package:lexiread/core/ai/readability_grader.dart';
import 'package:lexiread/core/analytics/analytics_rules.dart';
import 'package:lexiread/core/analytics/analytics_schema.dart';
import 'package:lexiread/core/analytics/analytics_service.dart';
import 'package:lexiread/core/db/app_database.dart';
import 'package:lexiread/core/db/models.dart';
import 'package:lexiread/core/network/network_state.dart';
import 'package:lexiread/core/sync/conflict_resolver.dart';
import 'package:lexiread/core/sync/sync_engine.dart';
import 'package:lexiread/features/auth/token_service.dart';
import 'package:lexiread/features/insights/insights_repository.dart';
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
  TestWidgetsFlutterBinding.ensureInitialized();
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

    test(
      'pruneQueue deletes expired sent rows and FIFO-caps pending queue overflow',
      () async {
        final prefs = await SharedPreferences.getInstance();
        final appDb = AppDatabase(
          customDbPath: p.join(tempDir.path, 'prune.db'),
          customFactory: databaseFactoryFfi,
        );
        final service = AnalyticsService(
          db: appDb,
          prefs: prefs,
          readNetwork: () =>
              const NetworkConfigState(simulatedAirplaneMode: true),
          transport: _StubTransport(),
          startPeriodicTimer: false,
        );

        final now = DateTime(2026, 12, 7, 12, 0);
        final oldSentTs = now
            .subtract(const Duration(days: 40))
            .millisecondsSinceEpoch;
        final recentSentTs = now
            .subtract(const Duration(days: 5))
            .millisecondsSinceEpoch;

        final db = await appDb.database;
        // Insert 1 expired sent row and 1 recent sent row
        await db.insert('analytics_events', {
          'event_id': 'evt_old_sent',
          'event_name': 'page_view',
          'user_id': 'u1',
          'device_id': 'd1',
          'session_id': 's1',
          'app_version': '1.0.0',
          'platform': 'ios',
          'network_type': 'wifi',
          'ts': oldSentTs,
          'payload_json': '{"page_name":"article_list"}',
          'status': 'sent',
          'retry_count': 0,
          'next_retry_at': 0,
          'created_at': oldSentTs,
        });
        await db.insert('analytics_events', {
          'event_id': 'evt_recent_sent',
          'event_name': 'page_view',
          'user_id': 'u1',
          'device_id': 'd1',
          'session_id': 's1',
          'app_version': '1.0.0',
          'platform': 'ios',
          'network_type': 'wifi',
          'ts': recentSentTs,
          'payload_json': '{"page_name":"article_list"}',
          'status': 'sent',
          'retry_count': 0,
          'next_retry_at': 0,
          'created_at': recentSentTs,
        });

        // Insert 5 pending events -> cap at maxPending = 3 should FIFO-evict 2 oldest
        for (int i = 0; i < 5; i++) {
          await service.track(
            AnalyticsEventName.pageView,
            {'page_name': 'p_$i'},
            customEventId: 'evt_pend_$i',
            timestamp: now.add(Duration(seconds: i)),
          );
        }

        final pruned = await service.pruneQueue(
          maxPending: 3,
          sentRetention: const Duration(days: 30),
          nowOverride: now,
        );
        expect(pruned.prunedSent, 1);
        expect(pruned.prunedPending, 2);
        expect(service.stats.sentCount, 1);
        expect(service.stats.pendingCount, 3);

        // Verify the 3 newest pending rows survived FIFO eviction
        final remainingPending = await db.query(
          'analytics_events',
          where: "status = 'pending'",
          orderBy: 'ts ASC',
        );
        expect(remainingPending.map((r) => r['event_id']).toList(), [
          'evt_pend_2',
          'evt_pend_3',
          'evt_pend_4',
        ]);

        service.dispose();
        await appDb.close();
      },
    );

    test(
      'SyncEngine persists incremental since cursor and attaches Bearer JWT',
      () async {
        final prefs = await SharedPreferences.getInstance();
        final appDb = AppDatabase(
          customDbPath: p.join(tempDir.path, 'sync_cursor.db'),
          customFactory: databaseFactoryFfi,
        );
        final pullSinceValues = <String?>[];
        final authHeaders = <String?>[];
        int serverClock = 1796600001000;

        final mockClient = MockClient((request) async {
          authHeaders.add(request.headers['Authorization']);
          if (request.url.path == '/api/sync/push') {
            return http.Response(
              jsonEncode({
                'ok': true,
                'conflicts_resolved': 0,
                'server_ts': serverClock,
              }),
              200,
            );
          }
          if (request.url.path == '/api/sync/pull') {
            pullSinceValues.add(request.url.queryParameters['since']);
            serverClock += 5000;
            return http.Response(
              jsonEncode({
                'user_id': 'u_sync',
                'reading_progress': [],
                'vocabulary': [],
                'server_ts': serverClock,
              }),
              200,
            );
          }
          return http.Response('Not Found', 404);
        });

        final engine = SyncEngine(
          db: appDb,
          prefs: prefs,
          readNetwork: () => const NetworkConfigState(
            simulatedAirplaneMode: false,
            transportMode: SyncTransportMode.localServer,
          ),
          httpClient: mockClient,
        );

        final r1 = await engine.syncNow(
          userId: 'u_sync',
          accessToken: 'jwt_token_demo',
        );
        expect(r1.success, isTrue);
        expect(pullSinceValues.first, '0');
        expect(engine.lastSyncTimestamp('u_sync'), 1796600006000);

        final r2 = await engine.syncNow(
          userId: 'u_sync',
          accessToken: 'jwt_token_demo',
        );
        expect(r2.success, isTrue);
        expect(pullSinceValues.last, '1796600006000');
        expect(authHeaders.every((h) => h == 'Bearer jwt_token_demo'), isTrue);

        await appDb.close();
      },
    );

    test(
      'InsightsRepository.runLiveSqlReports executes all 4 analytical queries including GLM/Quiz',
      () async {
        final prefs = await SharedPreferences.getInstance();
        final appDb = AppDatabase(
          customDbPath: p.join(tempDir.path, 'live_sql.db'),
          customFactory: databaseFactoryFfi,
        );
        final service = AnalyticsService(
          db: appDb,
          prefs: prefs,
          readNetwork: () =>
              const NetworkConfigState(simulatedAirplaneMode: true),
          transport: _StubTransport(),
          startPeriodicTimer: false,
        );

        await service.track(AnalyticsEventName.articleListExpose, {
          'article_id': 'art_tech_01',
          'category': 'tech',
          'difficulty': 'B2',
          'position': 0,
          'visible_ratio': 0.9,
          'dwell_ms': 600,
        });
        await service.track(AnalyticsEventName.articleOpen, {
          'article_id': 'art_tech_01',
          'category': 'tech',
          'difficulty': 'B2',
          'source': 'list',
          'is_offline_hit': true,
        });
        await service.track(AnalyticsEventName.readDuration, {
          'article_id': 'art_tech_01',
          'duration_ms': 45000,
          'max_scroll_depth': 1.0,
          'current_depth': 1.0,
        });
        await service.track(AnalyticsEventName.wordLookup, {
          'article_id': 'art_tech_01',
          'word': 'pragmatic',
          'paragraph_index': 0,
          'dict_source': 'bundled',
        });
        await service.track(AnalyticsEventName.articleFinish, {
          'article_id': 'art_tech_01',
          'total_read_seconds': 45,
          'word_collected_count': 1,
        });
        await service.track(AnalyticsEventName.aiInference, {
          'feature': 'word_explain',
          'model': 'glm-4-flash',
          'source': 'glm_direct',
          'cache_hit': false,
          'latency_ms': 380,
          'total_tokens': 195,
          'fallback_used': false,
          'article_id': 'art_tech_01',
        });
        await service.track(AnalyticsEventName.quizSubmit, {
          'article_id': 'art_tech_01',
          'difficulty': 'B2',
          'score': 3,
          'total_questions': 3,
          'passed': true,
          'duration_ms': 28000,
          'source': 'glm_direct',
        });
        await service.track(AnalyticsEventName.vocabReview, {
          'word': 'pragmatic',
          'rating': 'good',
          'new_interval_days': 6,
          'ease_factor': 2.5,
          'review_count': 2,
          'response_ms': 2200,
        });
        await service.flushWriteBuffer();

        final insightsRepo = InsightsRepository(db: appDb);
        final reports = await insightsRepo.runLiveSqlReports();
        expect(reports.length, 5);
        expect(reports[0].rows, isNotEmpty);
        expect(reports[1].rows, isNotEmpty);
        expect(reports[2].rows, isNotEmpty);
        expect(reports[3].rows, isNotEmpty);
        expect(reports[4].rows, isNotEmpty);
        expect(reports[1].columns, contains('finish_rate_pct'));
        expect(reports[2].columns, contains('offline_hit_pct'));
        expect(reports[3].columns, contains('quiz_pass_pct'));
        expect(reports[4].columns, contains('avg_next_interval_days'));

        service.dispose();
        await appDb.close();
      },
    );

    test(
      'Zhipu GLM AiAssistantService routes via Keychain key, caches in SQLite v4 & degrades offline',
      () async {
        final prefs = await SharedPreferences.getInstance();
        final appDb = AppDatabase(
          customDbPath: p.join(tempDir.path, 'glm_ai.db'),
          customFactory: databaseFactoryFfi,
        );
        final analytics = AnalyticsService(
          db: appDb,
          prefs: prefs,
          readNetwork: () =>
              const NetworkConfigState(simulatedAirplaneMode: true),
          transport: _StubTransport(),
          startPeriodicTimer: false,
        );
        final keyStore = GlmKeyStore(prefs: prefs);
        await keyStore.saveApiKey('zhipu_demo_personal_key');

        int glmCalls = 0;
        var netState = const NetworkConfigState(
          simulatedAirplaneMode: false,
          transportMode: SyncTransportMode.mock,
        );
        final mockHttp = MockClient((req) async {
          glmCalls++;
          expect(
            req.headers['Authorization'],
            'Bearer zhipu_demo_personal_key',
          );
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          expect(body['response_format']['type'], 'json_object');
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'model': 'glm-4-flash',
                'usage': {'total_tokens': 160},
                'choices': [
                  {
                    'message': {
                      'content': jsonEncode({
                        'contextual_meaning_zh': '务实且可落地的（工程语境）',
                        'contextual_meaning_en': 'practical and realistic',
                        'grammar_note': '形容词作前置定语修饰 alternative。',
                        'collocations': ['pragmatic alternative'],
                        'memory_tip': '词根 pragma 表示实务。',
                      }),
                    },
                  },
                ],
              }),
            ),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        });

        final ai = AiAssistantService(
          db: appDb,
          keyStore: keyStore,
          readNetwork: () => netState,
          readJwt: () => 'jwt_demo',
          analytics: analytics,
          httpClient: mockHttp,
        );

        const localLookup = DictionaryLookupResult(
          entry: DictionaryEntry(
            word: 'pragmatic',
            phonetic: '/præɡˈmæt.ɪk/',
            partOfSpeech: 'adj.',
            meaningZh: '务实的',
            meaningEn: 'practical',
            exampleSentence: 'A pragmatic design.',
          ),
          matchedLemma: 'pragmatic',
          isFromBundledDict: true,
        );

        // 1st call hits GLM direct API and caches in SQLite v4
        final r1 = await ai.explainWordInContext(
          rawWord: 'pragmatic',
          contextSentence: 'Local-first apps offer a pragmatic alternative.',
          articleId: 'art_tech_01',
          articleTitle: 'Local-First Software',
          localLookup: localLookup,
        );
        expect(r1.source, AiProviderSource.glmDirect);
        expect(r1.fromCache, isFalse);
        expect(r1.totalTokens, 160);
        expect(glmCalls, 1);

        // 2nd identical lookup hits SQLite v4 cache with 0 network calls (even offline!)
        netState = const NetworkConfigState(simulatedAirplaneMode: true);
        final r2 = await ai.explainWordInContext(
          rawWord: 'pragmatic',
          contextSentence: 'Local-first apps offer a pragmatic alternative.',
          articleId: 'art_tech_01',
          articleTitle: 'Local-First Software',
          localLookup: localLookup,
        );
        expect(r2.fromCache, isTrue);
        expect(r2.contextualMeaningZh, r1.contextualMeaningZh);
        expect(glmCalls, 1);

        // Hybrid ReadabilityGrader distinguishes simple vs complex prose deterministically
        final simple = ReadabilityGrader.analyze([
          'The sun is up. We walk to the park and drink warm tea with friends.',
        ]);
        final academic = ReadabilityGrader.analyze([
          'Asynchronous distributed architectures systematically amortize cryptographic verification overhead across heterogeneous computational environments while preserving deterministic eventual consistency guarantees.',
        ]);
        expect(
          academic.fleschKincaidGrade,
          greaterThan(simple.fleschKincaidGrade),
        );
        expect(simple.suggestedCefr, anyOf('A2', 'B1'));
        expect(academic.suggestedCefr, anyOf('B2', 'C1'));

        analytics.dispose();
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
