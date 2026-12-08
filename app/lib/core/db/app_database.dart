import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

import '../../features/auth/token_service.dart';
import 'schema.dart';

/// Offline-first SQLite manager supporting WAL mode, transactional versioned
/// migrations (`v1 -> v2`), and idempotent first-launch seed loading.
class AppDatabase {
  AppDatabase({
    this.customDbPath,
    this.customFactory,
    this.targetVersion = kCurrentDbVersion,
  });

  final String? customDbPath;
  final DatabaseFactory? customFactory;
  final int targetVersion;

  Database? _db;
  bool _seedVerified = false;
  int _dataRevision = 0;

  static const _kSeedVersionPrefKey = 'lexi_db_seeded_version';

  bool get isOpen => _db != null && _db!.isOpen;
  int get dataRevision => _dataRevision;

  void bumpRevision() {
    _dataRevision++;
  }

  Future<Database> get database async {
    if (_db != null && _db!.isOpen) return _db!;
    _db = await _open();
    return _db!;
  }

  Future<Database> _open() async {
    final factory = customFactory ?? databaseFactory;
    final dbPath =
        customDbPath ?? p.join(await factory.getDatabasesPath(), 'lexiread.db');

    final db = await factory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: targetVersion,
        onConfigure: (db) async {
          await _tryPragma(db, 'PRAGMA foreign_keys = ON');
          // Enable WAL + memory-mapped I/O + 16MB page cache on file-backed DBs.
          // Wrapped gracefully because HarmonyOS RdbStore runs WAL by default and
          // rejects PRAGMA queries through querySql().
          if (dbPath != inMemoryDatabasePath) {
            await _tryPragma(
              db,
              'PRAGMA journal_mode = WAL',
              useRawQuery: true,
            );
            await _tryPragma(db, 'PRAGMA synchronous = NORMAL');
            await _tryPragma(db, 'PRAGMA temp_store = MEMORY');
            await _tryPragma(
              db,
              'PRAGMA cache_size = -16000',
              useRawQuery: true,
            );
            await _tryPragma(
              db,
              'PRAGMA mmap_size = 67108864',
              useRawQuery: true,
            );
          }
        },
        onCreate: (db, version) async {
          // sqflite already runs onCreate inside an atomic transaction; avoid
          // nested db.transaction() calls which can fail on HarmonyOS RdbStore.
          for (final sql in kSchemaV1Statements) {
            await db.execute(sql);
          }
          if (version >= 2) {
            for (final sql in kSchemaV2MigrationStatements) {
              await db.execute(sql);
            }
          }
          if (version >= 3) {
            for (final sql in kSchemaV3MigrationStatements) {
              await _executeOptionalFts(db, sql);
            }
          }
          if (version >= 4) {
            for (final sql in kSchemaV4MigrationStatements) {
              await db.execute(sql);
            }
          }
          if (version >= 5) {
            for (final sql in kSchemaV5MigrationStatements) {
              await db.execute(sql);
            }
          }
        },
        onUpgrade: (db, oldVersion, newVersion) async {
          if (oldVersion < 2 && newVersion >= 2) {
            for (final sql in kSchemaV2MigrationStatements) {
              await db.execute(sql);
            }
          }
          if (oldVersion < 3 && newVersion >= 3) {
            for (final sql in kSchemaV3MigrationStatements) {
              await _executeOptionalFts(db, sql);
            }
            await _rebuildFtsIndex(db);
          }
          if (oldVersion < 4 && newVersion >= 4) {
            for (final sql in kSchemaV4MigrationStatements) {
              await db.execute(sql);
            }
          }
          if (oldVersion < 5 && newVersion >= 5) {
            for (final sql in kSchemaV5MigrationStatements) {
              await db.execute(sql);
            }
          }
        },
      ),
    );
    return db;
  }

  /// Idempotently seeds bundled articles + demo account & sample learning history
  /// on first launch so the app is immediately rich in airplane mode.
  Future<void> seedInitialData({
    String? articlesJsonOverride,
    SharedPreferences? prefs,
  }) async {
    if (_seedVerified) return;
    if (prefs != null && prefs.getInt(_kSeedVersionPrefKey) == targetVersion) {
      _seedVerified = true;
      return;
    }
    final db = await database;
    final now = DateTime.now().millisecondsSinceEpoch;

    // 1. Seed 24 bundled articles idempotently
    final countResult = await db.rawQuery(
      'SELECT COUNT(*) AS cnt FROM articles',
    );
    final articleCount = (countResult.first['cnt'] as int?) ?? 0;
    if (articleCount == 0) {
      final rawJson =
          articlesJsonOverride ??
          await rootBundle.loadString('assets/seed/articles.json');
      final decoded = jsonDecode(rawJson) as List<dynamic>;
      await db.transaction((txn) async {
        final batch = txn.batch();
        for (final item in decoded) {
          final map = item as Map<String, dynamic>;
          batch.insert('articles', {
            'id': map['id'] as String,
            'title': map['title'] as String,
            'subtitle': map['subtitle'] as String,
            'summary': map['summary'] as String,
            'category': map['category'] as String,
            'difficulty': map['difficulty'] as String,
            'cover_asset': map['cover_asset'] as String,
            'author': map['author'] as String,
            'word_count': map['word_count'] as int,
            'estimated_minutes': map['estimated_minutes'] as int,
            'paragraphs_json': jsonEncode(map['paragraphs']),
            'is_cached': 1,
            'published_at': map['published_at'] as String,
            'updated_at': now,
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
        }
        await batch.commit(noResult: true);
        if (targetVersion >= 3) {
          await _rebuildFtsIndex(txn);
        }
      });
    } else if (targetVersion >= 3) {
      try {
        final ftsCount =
            ((await db.rawQuery(
                  'SELECT COUNT(*) AS cnt FROM articles_fts',
                )).first['cnt']
                as int?) ??
            0;
        if (ftsCount == 0) {
          await db.transaction((txn) async {
            await _rebuildFtsIndex(txn);
          });
        }
      } catch (_) {
        // FTS5 virtual table unavailable on this SQLite build; LIKE fallback active
      }
    }

    // 2. Seed Demo Account (idempotent) so reviewers can 1-tap login offline
    const demoUserId = 'usr_demo_lexiread';
    const demoEmail = 'reader@lexiread.app';
    final existingDemo = await db.query(
      'users',
      where: 'id = ?',
      whereArgs: [demoUserId],
      limit: 1,
    );
    if (existingDemo.isEmpty) {
      final token = TokenService.issueMockJwt(
        userId: demoUserId,
        email: demoEmail,
        displayName: 'Alex Lin',
      );
      await db.transaction((txn) async {
        await txn.insert('users', {
          'id': demoUserId,
          'email': demoEmail,
          'password_hash': TokenService.hashPassword('Lexi1234!'),
          'display_name': 'Alex Lin',
          'access_token': token.token,
          'token_expires_at': token.expiresAt,
          'last_login_at': now,
          'created_at': now - const Duration(days: 7).inMilliseconds,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);

        // Seed realistic initial reading progress for Demo account (if those articles exist)
        final seedArticles = await txn.query(
          'articles',
          columns: ['id'],
          where: 'id IN (?, ?, ?)',
          whereArgs: ['art_tech_01', 'art_biz_03', 'art_cul_01'],
        );
        final availableIds = seedArticles.map((r) => r['id'] as String).toSet();

        if (availableIds.contains('art_tech_01')) {
          await txn.insert('reading_progress', {
            'user_id': demoUserId,
            'article_id': 'art_tech_01',
            'progress_percent': 0.56,
            'scroll_offset': 420.0,
            'last_paragraph_index': 2,
            'is_completed': 0,
            'completed_at': null,
            'total_read_seconds': 215,
            'version': 2,
            'sync_status': 'synced',
            'updated_at': now - const Duration(hours: 5).inMilliseconds,
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
        }

        if (availableIds.contains('art_biz_03')) {
          await txn.insert('reading_progress', {
            'user_id': demoUserId,
            'article_id': 'art_biz_03',
            'progress_percent': 1.0,
            'scroll_offset': 980.0,
            'last_paragraph_index': 5,
            'is_completed': 1,
            'completed_at':
                now - const Duration(days: 1, hours: 2).inMilliseconds,
            'total_read_seconds': 340,
            'version': 4,
            'sync_status': 'synced',
            'updated_at':
                now - const Duration(days: 1, hours: 2).inMilliseconds,
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
        }

        if (availableIds.contains('art_cul_01')) {
          await txn.insert('reading_progress', {
            'user_id': demoUserId,
            'article_id': 'art_cul_01',
            'progress_percent': 1.0,
            'scroll_offset': 920.0,
            'last_paragraph_index': 5,
            'is_completed': 1,
            'completed_at':
                now - const Duration(days: 2, hours: 4).inMilliseconds,
            'total_read_seconds': 285,
            'version': 3,
            'sync_status': 'synced',
            'updated_at':
                now - const Duration(days: 2, hours: 4).inMilliseconds,
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
        }

        // Seed 4 sample vocabulary items linked back to exact paragraphs
        if (availableIds.contains('art_tech_01')) {
          await txn.insert('vocabulary', {
            'id': 'voc_seed_01',
            'user_id': demoUserId,
            'word': 'pragmatic',
            'word_normalized': 'pragmatic',
            'phonetic': '/præɡˈmæt.ɪk/',
            'part_of_speech': 'adj.',
            'meaning_zh': '务实的；实用主义的',
            'meaning_en': 'dealing with things sensibly and realistically',
            'example_sentence':
                'Local-first software proposes a refreshingly pragmatic alternative.',
            'article_id': 'art_tech_01',
            'paragraph_index': 1,
            'context_sentence':
                'Local-first software proposes a refreshingly pragmatic alternative.',
            'is_deleted': 0,
            'deleted_at': null,
            'version': 1,
            'sync_status': 'synced',
            'created_at': now - const Duration(hours: 5).inMilliseconds,
            'updated_at': now - const Duration(hours: 5).inMilliseconds,
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
          await txn.insert('vocabulary', {
            'id': 'voc_seed_02',
            'user_id': demoUserId,
            'word': 'idempotent',
            'word_normalized': 'idempotent',
            'phonetic': '/ˌaɪ.demˈpoʊ.tənt/',
            'part_of_speech': 'adj.',
            'meaning_zh': '幂等的（多次执行结果一致）',
            'meaning_en':
                'producing the same result whether executed once or multiple times',
            'example_sentence':
                'Every mutation must be idempotent, ordered, and resilient.',
            'article_id': 'art_tech_01',
            'paragraph_index': 2,
            'context_sentence':
                'Every mutation must be idempotent, ordered, and resilient against sudden process termination.',
            'is_deleted': 0,
            'deleted_at': null,
            'version': 1,
            'sync_status': 'synced',
            'created_at': now - const Duration(hours: 4).inMilliseconds,
            'updated_at': now - const Duration(hours: 4).inMilliseconds,
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
        }

        if (availableIds.contains('art_cul_01')) {
          await txn.insert('vocabulary', {
            'id': 'voc_seed_03',
            'user_id': demoUserId,
            'word': 'serendipity',
            'word_normalized': 'serendipity',
            'phonetic': '/ˌser.ənˈdɪp.ə.ti/',
            'part_of_speech': 'n.',
            'meaning_zh': '意外之喜；偶遇之美',
            'meaning_en':
                'the occurrence of finding valuable things by pleasant chance',
            'example_sentence':
                'An imaginative bookseller sparks genuine serendipity.',
            'article_id': 'art_cul_01',
            'paragraph_index': 1,
            'context_sentence':
                'An imaginative bookseller places an unfamiliar essay collection beside a classic novel and sparks genuine serendipity.',
            'is_deleted': 0,
            'deleted_at': null,
            'version': 1,
            'sync_status': 'synced',
            'created_at': now - const Duration(days: 2).inMilliseconds,
            'updated_at': now - const Duration(days: 2).inMilliseconds,
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
        }

        // Seed 6 days of daily reading history for a realistic Insights 7-day chart & 4-day streak
        final today = DateTime.now();
        final sampleDays =
            <(int daysAgo, int seconds, int finished, int words)>[
              (5, 420, 1, 3),
              (4, 290, 0, 1),
              (3, 510, 1, 2),
              (2, 640, 1, 4),
              (1, 480, 1, 2),
              (0, 215, 0, 2),
            ];
        for (final (daysAgo, seconds, finished, words) in sampleDays) {
          final d = today.subtract(Duration(days: daysAgo));
          final dateStr =
              '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
          await txn.insert('daily_reading_stats', {
            'user_id': demoUserId,
            'read_date': dateStr,
            'read_seconds': seconds,
            'articles_finished': finished,
            'words_collected': words,
            'updated_at': now,
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
        }

        // Seed sample historical analytics events so funnel & SQL queries have rich baseline data
        final histEvents = [
          (
            'evt_seed_01',
            'article_list_expose',
            'art_tech_01',
            3,
            {
              'article_id': 'art_tech_01',
              'category': 'tech',
              'difficulty': 'B2',
              'position': 0,
              'visible_ratio': 0.92,
              'dwell_ms': 1420,
            },
          ),
          (
            'evt_seed_02',
            'article_open',
            'art_tech_01',
            3,
            {
              'article_id': 'art_tech_01',
              'category': 'tech',
              'difficulty': 'B2',
              'source': 'list',
              'is_offline_hit': true,
            },
          ),
          (
            'evt_seed_03',
            'read_duration',
            'art_tech_01',
            3,
            {
              'article_id': 'art_tech_01',
              'duration_ms': 215000,
              'max_scroll_depth': 0.56,
              'current_depth': 0.56,
            },
          ),
          (
            'evt_seed_04',
            'article_list_expose',
            'art_biz_03',
            1,
            {
              'article_id': 'art_biz_03',
              'category': 'business',
              'difficulty': 'B2',
              'position': 2,
              'visible_ratio': 0.88,
              'dwell_ms': 1150,
            },
          ),
          (
            'evt_seed_05',
            'article_open',
            'art_biz_03',
            1,
            {
              'article_id': 'art_biz_03',
              'category': 'business',
              'difficulty': 'B2',
              'source': 'list',
              'is_offline_hit': true,
            },
          ),
          (
            'evt_seed_06',
            'read_duration',
            'art_biz_03',
            1,
            {
              'article_id': 'art_biz_03',
              'duration_ms': 340000,
              'max_scroll_depth': 0.98,
              'current_depth': 0.98,
            },
          ),
          (
            'evt_seed_07',
            'article_finish',
            'art_biz_03',
            1,
            {
              'article_id': 'art_biz_03',
              'total_read_seconds': 340,
              'word_collected_count': 2,
              'streak_days': 3,
            },
          ),
          (
            'evt_seed_08',
            'article_list_expose',
            'art_cul_01',
            2,
            {
              'article_id': 'art_cul_01',
              'category': 'culture',
              'difficulty': 'B1',
              'position': 4,
              'visible_ratio': 0.85,
              'dwell_ms': 980,
            },
          ),
          (
            'evt_seed_09',
            'article_open',
            'art_cul_01',
            2,
            {
              'article_id': 'art_cul_01',
              'category': 'culture',
              'difficulty': 'B1',
              'source': 'list',
              'is_offline_hit': true,
            },
          ),
          (
            'evt_seed_10',
            'read_duration',
            'art_cul_01',
            2,
            {
              'article_id': 'art_cul_01',
              'duration_ms': 285000,
              'max_scroll_depth': 1.0,
              'current_depth': 1.0,
            },
          ),
          (
            'evt_seed_11',
            'article_finish',
            'art_cul_01',
            2,
            {
              'article_id': 'art_cul_01',
              'total_read_seconds': 285,
              'word_collected_count': 1,
              'streak_days': 2,
            },
          ),
          (
            'evt_seed_12',
            'article_list_expose',
            'art_day_01',
            0,
            {
              'article_id': 'art_day_01',
              'category': 'daily',
              'difficulty': 'A2',
              'position': 1,
              'visible_ratio': 0.79,
              'dwell_ms': 860,
            },
          ),
        ];
        for (final (evtId, name, _, daysAgo, payload) in histEvents) {
          final ts = now - Duration(days: daysAgo, hours: 2).inMilliseconds;
          await txn.insert('analytics_events', {
            'event_id': evtId,
            'event_name': name,
            'user_id': demoUserId,
            'device_id': 'dev_seed_ios_sim',
            'session_id': 'ses_seed_d$daysAgo',
            'app_version': '1.0.0+1',
            'platform': 'ios',
            'network_type': 'offline',
            'ts': ts,
            'payload_json': jsonEncode(payload),
            'status': 'sent',
            'retry_count': 0,
            'next_retry_at': 0,
            'last_error': null,
            'created_at': ts,
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
        }
      });
    }

    _seedVerified = true;
    _dataRevision++;
    if (prefs != null) {
      await prefs.setInt(_kSeedVersionPrefKey, targetVersion);
    }
  }

  /// Helper to format `YYYY-MM-DD` for local calendar date rollups.
  static String formatDateKey(DateTime dt) {
    return '${dt.year.toString().padLeft(4, '0')}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
  }

  /// Idempotently increments daily reading stats rollup for Insights chart.
  Future<void> recordDailyStats({
    required String userId,
    int addReadSeconds = 0,
    int addArticlesFinished = 0,
    int addWordsCollected = 0,
    DateTime? date,
  }) async {
    final db = await database;
    final dateKey = formatDateKey(date ?? DateTime.now());
    final now = DateTime.now().millisecondsSinceEpoch;
    await db.rawInsert(
      '''
      INSERT INTO daily_reading_stats (user_id, read_date, read_seconds, articles_finished, words_collected, updated_at)
      VALUES (?, ?, ?, ?, ?, ?)
      ON CONFLICT(user_id, read_date) DO UPDATE SET
        read_seconds = read_seconds + excluded.read_seconds,
        articles_finished = articles_finished + excluded.articles_finished,
        words_collected = MAX(0, words_collected + excluded.words_collected),
        updated_at = excluded.updated_at
      ''',
      [
        userId,
        dateKey,
        addReadSeconds,
        addArticlesFinished,
        addWordsCollected,
        now,
      ],
    );
    _dataRevision++;
  }

  /// Keeps `articles_fts` synchronized when importing or updating a custom article.
  Future<void> upsertArticleFts(
    DatabaseExecutor executor, {
    required String articleId,
    required String title,
    required String subtitle,
    required String summary,
    required List<String> paragraphs,
  }) async {
    try {
      await executor.delete(
        'articles_fts',
        where: 'article_id = ?',
        whereArgs: [articleId],
      );
      await executor.insert('articles_fts', {
        'article_id': articleId,
        'title': title,
        'subtitle': subtitle,
        'summary': summary,
        'body': paragraphs.join(' '),
      });
    } catch (_) {
      // Gracefully degrade when platform SQLite lacks FTS5 (LIKE search remains active).
    }
  }

  Future<void> _tryPragma(
    Database db,
    String sql, {
    bool useRawQuery = false,
  }) async {
    try {
      if (useRawQuery) {
        await db.rawQuery(sql);
      } else {
        await db.execute(sql);
      }
    } catch (_) {
      // Ignore platform-unsupported PRAGMA statements (e.g., HarmonyOS RdbStore).
    }
  }

  Future<void> _executeOptionalFts(Database db, String sql) async {
    if (!sql.contains('articles_fts')) {
      await db.execute(sql);
      return;
    }
    try {
      await db.execute(sql);
    } catch (_) {
      // Fall back to LIKE search when FTS5 extension is unavailable.
    }
  }

  Future<void> _rebuildFtsIndex(DatabaseExecutor executor) async {
    try {
      await executor.execute('DELETE FROM articles_fts');
      final rows = await executor.query(
        'articles',
        columns: ['id', 'title', 'subtitle', 'summary', 'paragraphs_json'],
      );
      final batch = executor.batch();
      for (final row in rows) {
        final raw = row['paragraphs_json'] as String;
        final body = (jsonDecode(raw) as List<dynamic>).join(' ');
        batch.insert('articles_fts', {
          'article_id': row['id'] as String,
          'title': row['title'] as String,
          'subtitle': row['subtitle'] as String,
          'summary': row['summary'] as String,
          'body': body,
        });
      }
      await batch.commit(noResult: true);
    } catch (_) {
      // Skip FTS population if virtual table is unsupported on this runtime.
    }
  }

  Future<void> close() async {
    if (_db != null && _db!.isOpen) {
      await _db!.close();
      _db = null;
    }
  }
}
