import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lexiread/core/analytics/analytics_schema.dart';
import 'package:lexiread/core/analytics/analytics_service.dart';
import 'package:lexiread/core/db/app_database.dart';
import 'package:lexiread/core/db/models.dart';
import 'package:lexiread/core/network/network_state.dart';
import 'package:lexiread/core/sync/sync_engine.dart';
import 'package:lexiread/features/articles/article_repository.dart';
import 'package:lexiread/features/insights/insights_repository.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _NoopTransport implements AnalyticsTransport {
  @override
  Future<BatchUploadResult> uploadBatch(
    List<AnalyticsEventRecord> events,
  ) async {
    return BatchUploadResult(
      success: true,
      attemptedCount: events.length,
      acceptedCount: events.length,
      duplicateCount: 0,
      latencyMs: 1,
      timestamp: DateTime.now(),
      transportLabel: 'noop',
    );
  }
}

void main() {
  sqfliteFfiInit();

  test('Client hot-path micro-benchmarks (disk SQLite)', () async {
    final tempDir = await Directory.systemTemp.createTemp('lexi_perf_bench_');
    addTearDown(() async {
      if (tempDir.existsSync()) await tempDir.delete(recursive: true);
    });

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final seedJson = await File('assets/seed/articles.json').readAsString();

    final appDb = AppDatabase(
      customDbPath: p.join(tempDir.path, 'bench.db'),
      customFactory: databaseFactoryFfi,
    );
    await appDb.seedInitialData(articlesJsonOverride: seedJson);

    final syncEngine = SyncEngine(
      db: appDb,
      readNetwork: () => const NetworkConfigState(simulatedAirplaneMode: true),
    );
    final articleRepo = ArticleRepository(db: appDb, syncEngine: syncEngine);
    final insightsRepo = InsightsRepository(db: appDb);

    final analytics = AnalyticsService(
      db: appDb,
      prefs: prefs,
      readNetwork: () => const NetworkConfigState(simulatedAirplaneMode: true),
      transport: _NoopTransport(),
      startPeriodicTimer: false,
    );

    // 1. Benchmark 200 sequential analytics.track() calls + durable SQLite commit
    final swTrack = Stopwatch()..start();
    for (int i = 0; i < 200; i++) {
      await analytics.track(AnalyticsEventName.articleListExpose, {
        'article_id': 'art_tech_01',
        'category': 'tech',
        'difficulty': 'B2',
        'position': i,
        'visible_ratio': 0.9,
        'dwell_ms': 600,
      });
    }
    final uiTrackUs = swTrack.elapsedMicroseconds;
    await analytics.flushWriteBuffer();
    swTrack.stop();

    // 2. Benchmark 200 fetchAdjacentArticles() calls (1 cold + 199 warm)
    final swAdj = Stopwatch()..start();
    for (int i = 0; i < 200; i++) {
      await articleRepo.fetchAdjacentArticles('art_biz_03');
    }
    swAdj.stop();

    // 3. Benchmark 50 InsightsRepository.loadSnapshot() calls (1 cold + 49 warm)
    final swInsights = Stopwatch()..start();
    for (int i = 0; i < 50; i++) {
      await insightsRepo.loadSnapshot('usr_demo_lexiread');
    }
    swInsights.stop();

    // 4. Benchmark 100 cold-start seedInitialData() checks (already seeded)
    final swSeed = Stopwatch()..start();
    for (int i = 0; i < 100; i++) {
      await appDb.seedInitialData(articlesJsonOverride: seedJson);
    }
    swSeed.stop();

    // ignore: avoid_print
    print(
      'BENCH_RESULT: '
      'track_ui_200_ms=${(uiTrackUs / 1000).toStringAsFixed(2)} '
      '(${(uiTrackUs / 200).toStringAsFixed(1)}us/evt) '
      'durable_total_ms=${swTrack.elapsedMilliseconds} | '
      'adjacent_200_ms=${swAdj.elapsedMilliseconds} '
      '(${(swAdj.elapsedMicroseconds / 200).toStringAsFixed(1)}us/call) | '
      'insights_50_ms=${swInsights.elapsedMilliseconds} '
      '(${(swInsights.elapsedMicroseconds / 50).toStringAsFixed(1)}us/call) | '
      'seedCheck_100_ms=${(swSeed.elapsedMicroseconds / 1000).toStringAsFixed(2)}',
    );

    // Performance regression guardrails (generous bounds for shared CI runners)
    expect(swTrack.elapsedMilliseconds, lessThan(400));
    expect(swAdj.elapsedMilliseconds, lessThan(200));
    expect(swInsights.elapsedMilliseconds, lessThan(200));
    expect(swSeed.elapsedMilliseconds, lessThan(50));

    analytics.dispose();
    await appDb.close();
  });
}
