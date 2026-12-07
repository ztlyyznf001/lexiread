import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lexiread/core/db/app_database.dart';
import 'package:lexiread/core/db/models.dart';
import 'package:lexiread/core/network/network_state.dart';
import 'package:lexiread/core/sync/sync_engine.dart';
import 'package:lexiread/features/articles/article_repository.dart';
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
    'SQLite v1 -> v2 migration preserves data and creates rollup table & indexes',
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

      // Step 2: Re-open at v2 and verify lossless upgrade + new schema objects
      final v2Db = AppDatabase(
        customDbPath: dbPath,
        customFactory: databaseFactoryFfi,
        targetVersion: 2,
      );
      final rawV2 = await v2Db.database;

      final users = await rawV2.query(
        'users',
        where: 'id = ?',
        whereArgs: ['u_mig'],
      );
      expect(users.length, 1);
      expect(users.first['email'], 'mig@lexiread.app');

      final tables = await rawV2.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'daily_reading_stats'",
      );
      expect(tables.length, 1);

      final indexes = await rawV2.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'index' AND name IN ('idx_events_name_ts', 'idx_progress_completed')",
      );
      expect(indexes.length, 2);

      await v2Db.close();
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

      await appDb.close();
    },
  );
}
