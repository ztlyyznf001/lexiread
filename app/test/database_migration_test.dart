import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lexiread/core/db/app_database.dart';
import 'package:lexiread/core/db/models.dart';
import 'package:lexiread/core/network/network_state.dart';
import 'package:lexiread/core/sync/sync_engine.dart';
import 'package:lexiread/features/articles/article_repository.dart';
import 'package:lexiread/features/vocabulary/sm2_scheduler.dart';
import 'package:lexiread/features/vocabulary/vocabulary_repository.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();

  late Directory tempDir;
  late String seedArticlesJson;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('lexiread_db_test_');
    seedArticlesJson = await File('assets/seed/articles.json').readAsString();
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test(
    'SQLite v1 -> v2 -> v3 -> v4 migration preserves data and creates rollup, FTS5 & AI cache tables',
    () async {
      final dbPath = p.join(tempDir.path, 'migration.db');

      // Step 1: Open at v1 and insert a user row
      final v1Db = AppDatabase(
        customDbPath: dbPath,
        customFactory: databaseFactoryFfi,
        targetVersion: 1,
      );
      final rawV1 = await v1Db.database;
      await rawV1.insert('users', {
        'id': 'u_mig',
        'email': 'mig@lexiread.app',
        'password_hash': 'hash',
        'display_name': 'Migrator',
        'access_token': 'tok',
        'token_expires_at': 9999999999999,
        'last_login_at': 1000,
        'created_at': 1000,
      });
      await v1Db.close();

      // Step 2: Re-open at v2 and verify lossless upgrade + rollup table
      final v2Db = AppDatabase(
        customDbPath: dbPath,
        customFactory: databaseFactoryFfi,
        targetVersion: 2,
      );
      final rawV2 = await v2Db.database;
      final tablesV2 = await rawV2.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'daily_reading_stats'",
      );
      expect(tablesV2.length, 1);
      await v2Db.close();

      // Step 3: Re-open at v4 (crossing v3 + v4) and verify lossless upgrade
      final v4Db = AppDatabase(
        customDbPath: dbPath,
        customFactory: databaseFactoryFfi,
        targetVersion: 4,
      );
      final rawV4 = await v4Db.database;

      final users = await rawV4.query(
        'users',
        where: 'id = ?',
        whereArgs: ['u_mig'],
      );
      expect(users.length, 1);
      expect(users.first['email'], 'mig@lexiread.app');

      final tablesV4 = await rawV4.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name IN ('daily_reading_stats', 'search_history', 'articles_fts', 'ai_word_cache', 'article_ai_enrichments')",
      );
      expect(tablesV4.length, 5);

      final indexes = await rawV4.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'index' AND name IN ('idx_events_name_ts', 'idx_progress_completed', 'idx_search_history_recent', 'idx_ai_word_cache_created')",
      );
      expect(indexes.length, 4);

      await v4Db.close();

      // Step 4: Re-open at v5 and verify SM-2 columns + paragraph_translations table
      final v5Db = AppDatabase(
        customDbPath: dbPath,
        customFactory: databaseFactoryFfi,
        targetVersion: 5,
      );
      final rawV5 = await v5Db.database;
      final v5Tables = await rawV5.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'paragraph_translations'",
      );
      expect(v5Tables.length, 1);

      final vocabCols = (await rawV5.rawQuery(
        'PRAGMA table_info(vocabulary)',
      )).map((r) => r['name'] as String).toSet();
      expect(
        vocabCols,
        containsAll([
          'ease_factor',
          'interval_days',
          'review_count',
          'next_review_at',
          'last_reviewed_at',
        ]),
      );

      final v5Indexes = await rawV5.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'index' AND name = 'idx_vocab_due_review'",
      );
      expect(v5Indexes.length, 1);

      await v5Db.close();
    },
  );

  test(
    'seedInitialData is strictly idempotent and seeds all 24 articles',
    () async {
      final dbPath = p.join(tempDir.path, 'seed.db');
      final appDb = AppDatabase(
        customDbPath: dbPath,
        customFactory: databaseFactoryFfi,
      );

      await appDb.seedInitialData(articlesJsonOverride: seedArticlesJson);
      await appDb.seedInitialData(articlesJsonOverride: seedArticlesJson);

      final db = await appDb.database;
      final count = (await db.rawQuery(
        'SELECT COUNT(*) AS cnt FROM articles',
      )).first['cnt'];
      expect(count, 24);

      await appDb.close();
    },
  );

  test(
    'ArticleRepository progress save is idempotent, monotonic, and coalesces outbox',
    () async {
      final dbPath = p.join(tempDir.path, 'progress.db');
      final appDb = AppDatabase(
        customDbPath: dbPath,
        customFactory: databaseFactoryFfi,
      );
      await appDb.seedInitialData(articlesJsonOverride: seedArticlesJson);

      final sync = SyncEngine(
        db: appDb,
        readNetwork: () =>
            const NetworkConfigState(simulatedAirplaneMode: true),
      );
      final repo = ArticleRepository(db: appDb, syncEngine: sync);

      final p1 = await repo.saveReadingProgress(
        userId: 'u_test',
        articleId: 'art_tech_02',
        progressPercent: 0.45,
        scrollOffset: 380.0,
        lastParagraphIndex: 2,
        addReadSeconds: 30,
      );
      expect(p1.progressPercent, closeTo(0.45, 0.001));
      expect(p1.totalReadSeconds, 30);
      expect(p1.isCompleted, isFalse);

      final p2 = await repo.saveReadingProgress(
        userId: 'u_test',
        articleId: 'art_tech_02',
        progressPercent: 0.97,
        scrollOffset: 940.0,
        lastParagraphIndex: 5,
        addReadSeconds: 45,
      );
      expect(p2.isCompleted, isTrue);
      expect(p2.progressPercent, 1.0);
      expect(p2.totalReadSeconds, 75);
      expect(p2.version, 2);

      // Outbox should have coalesced to a single pending mutation for art_tech_02
      expect(sync.pendingOutboxCount, 1);

      await appDb.close();
    },
  );

  test(
    'VocabularyRepository supports collect, soft-delete tombstone, and restore undo',
    () async {
      final dbPath = p.join(tempDir.path, 'vocab.db');
      final appDb = AppDatabase(
        customDbPath: dbPath,
        customFactory: databaseFactoryFfi,
      );
      await appDb.seedInitialData(articlesJsonOverride: seedArticlesJson);

      final sync = SyncEngine(
        db: appDb,
        readNetwork: () =>
            const NetworkConfigState(simulatedAirplaneMode: true),
      );
      final vocabRepo = VocabularyRepository(db: appDb, syncEngine: sync);

      const sampleDict = DictionaryEntry(
        word: 'telemetry',
        phonetic: '/təˈlem.ə.tri/',
        partOfSpeech: 'n.',
        meaningZh: '遥测；埋点数据采集',
        meaningEn: 'automated collection of remote measurements',
        exampleSentence:
            'Rigorous telemetry starts with an explicit event schema.',
      );

      final collected = await vocabRepo.collectWord(
        userId: 'u_test',
        rawWord: 'Telemetry',
        dictEntry: sampleDict,
        articleId: 'art_tech_05',
        articleTitle: 'Why Telemetry Discipline Matters More Than Volume',
        paragraphIndex: 1,
        contextSentence:
            'Rigorous telemetry starts with an explicit event schema.',
      );
      expect(collected.wordNormalized, 'telemetry');

      var active = await vocabRepo.fetchActiveVocabulary('u_test');
      expect(active.length, 1);

      await vocabRepo.softDeleteWord(userId: 'u_test', vocabId: collected.id);
      active = await vocabRepo.fetchActiveVocabulary('u_test');
      expect(active, isEmpty);

      await vocabRepo.restoreWord(userId: 'u_test', vocabId: collected.id);
      active = await vocabRepo.fetchActiveVocabulary('u_test');
      expect(active.length, 1);
      expect(active.first.version, 3);

      // SM-2 review updates interval, ease factor, review_count & next_review_at
      final r1 = await vocabRepo.recordReview(
        userId: 'u_test',
        entry: active.first,
        rating: Sm2Rating.good,
      );
      expect(r1.reviewCount, 1);
      expect(r1.intervalDays, 1);
      expect(r1.nextReviewAt, greaterThan(0));

      final r2 = await vocabRepo.recordReview(
        userId: 'u_test',
        entry: r1,
        rating: Sm2Rating.good,
      );
      expect(r2.reviewCount, 2);
      expect(r2.intervalDays, 6);
      expect(r2.isMastered, isTrue);

      final reloaded = await vocabRepo.fetchActiveVocabulary('u_test');
      expect(reloaded.first.reviewCount, 2);
      expect(reloaded.first.intervalDays, 6);
      expect(reloaded.first.isMastered, isTrue);

      await appDb.close();
    },
  );

  test(
    'FTS5 offline search returns BM25 hits with snippets and persists search history',
    () async {
      final dbPath = p.join(tempDir.path, 'fts5_search.db');
      final appDb = AppDatabase(
        customDbPath: dbPath,
        customFactory: databaseFactoryFfi,
      );
      await appDb.seedInitialData(articlesJsonOverride: seedArticlesJson);

      final sync = SyncEngine(
        db: appDb,
        readNetwork: () =>
            const NetworkConfigState(simulatedAirplaneMode: true),
      );
      final repo = ArticleRepository(db: appDb, syncEngine: sync);

      final hits = await repo.searchArticles(
        userId: 'u_test',
        rawQuery: 'telemetry',
      );
      expect(hits, isNotEmpty);
      expect(hits.first.item.article.id, 'art_tech_05');
      expect(hits.first.matchedSnippet.toLowerCase(), contains('telemetry'));

      // Search history CRUD
      await repo.recordSearchQuery('u_test', 'telemetry');
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await repo.recordSearchQuery('u_test', 'coffee');
      var history = await repo.fetchSearchHistory('u_test');
      expect(history, ['coffee', 'telemetry']);

      await repo.deleteSearchQuery('u_test', 'coffee');
      history = await repo.fetchSearchHistory('u_test');
      expect(history, ['telemetry']);

      await repo.clearSearchHistory('u_test');
      history = await repo.fetchSearchHistory('u_test');
      expect(history, isEmpty);

      // Custom article import immediately indexes into FTS5 and supports AI metadata update
      final imported = await repo.importCustomArticle(
        title: 'Quantum Mesh Networks for Readers',
        category: 'tech',
        difficulty: 'B2',
        summary: 'Initial summary',
        paragraphs: [
          'Quantum mesh relays reduce tail latency across disconnected neighborhoods.',
        ],
        wordCount: 10,
        estimatedMinutes: 1,
      );
      final customHits = await repo.searchArticles(
        userId: 'u_test',
        rawQuery: 'Quantum',
      );
      expect(customHits.any((h) => h.item.article.id == imported.id), isTrue);

      await repo.updateArticleAiMetadata(
        articleId: imported.id,
        difficulty: 'C1',
        summary: 'GLM calibrated C1 summary',
      );
      final fetched = await repo.fetchArticleById(
        userId: 'u_test',
        articleId: imported.id,
      );
      expect(fetched?.article.difficulty, 'C1');
      expect(fetched?.article.summary, 'GLM calibrated C1 summary');

      await appDb.close();
    },
  );
}
