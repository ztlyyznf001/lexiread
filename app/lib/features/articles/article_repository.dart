import 'dart:math' as math;

import 'package:sqflite/sqflite.dart';

import '../../core/db/app_database.dart';
import '../../core/db/models.dart';
import '../../core/sync/sync_engine.dart';

class AdjacentArticles {
  const AdjacentArticles({this.previous, this.next});

  final Article? previous;
  final Article? next;
}

/// Offline-first Article & ReadingProgress Repository backed by SQLite.
class ArticleRepository {
  ArticleRepository({required AppDatabase db, required SyncEngine syncEngine})
    : _db = db,
      _syncEngine = syncEngine;

  final AppDatabase _db;
  final SyncEngine _syncEngine;

  // In-memory catalog cache of bundled read-only articles for O(1) adjacent lookup
  List<Article>? _orderedArticlesCache;
  Map<String, int>? _articleIndexById;

  void invalidateCatalogCache() {
    _orderedArticlesCache = null;
    _articleIndexById = null;
  }

  /// Fetches paginated articles with joined per-user reading progress.
  Future<List<ArticleWithProgress>> fetchArticlesPage({
    required String userId,
    String category = 'all',
    String difficulty = 'all',
    int limit = 8,
    int offset = 0,
  }) async {
    final db = await _db.database;
    final whereParts = <String>[];
    final args = <Object?>[userId];

    if (category != 'all') {
      whereParts.add('a.category = ?');
      args.add(category);
    }
    if (difficulty != 'all') {
      whereParts.add('a.difficulty = ?');
      args.add(difficulty);
    }

    final whereSql = whereParts.isEmpty
        ? ''
        : 'WHERE ${whereParts.join(' AND ')}';

    args.addAll([limit, offset]);

    final rows = await db.rawQuery('''
      SELECT
        a.*,
        p.progress_percent AS p_progress_percent,
        p.scroll_offset AS p_scroll_offset,
        p.last_paragraph_index AS p_last_paragraph_index,
        p.is_completed AS p_is_completed,
        p.completed_at AS p_completed_at,
        p.total_read_seconds AS p_total_read_seconds,
        p.version AS p_version,
        p.sync_status AS p_sync_status,
        p.updated_at AS p_updated_at
      FROM articles a
      LEFT JOIN reading_progress p
        ON p.article_id = a.id AND p.user_id = ?
      $whereSql
      ORDER BY a.published_at DESC, a.id ASC
      LIMIT ? OFFSET ?
      ''', args);

    return rows.map((row) {
      final article = Article.fromDb(row);
      ReadingProgress? progress;
      if (row['p_updated_at'] != null) {
        progress = ReadingProgress(
          userId: userId,
          articleId: article.id,
          progressPercent: (row['p_progress_percent'] as num).toDouble(),
          scrollOffset: (row['p_scroll_offset'] as num).toDouble(),
          lastParagraphIndex: row['p_last_paragraph_index'] as int,
          isCompleted: (row['p_is_completed'] as int) == 1,
          completedAt: row['p_completed_at'] as int?,
          totalReadSeconds: row['p_total_read_seconds'] as int,
          version: row['p_version'] as int,
          syncStatus: row['p_sync_status'] as String,
          updatedAt: row['p_updated_at'] as int,
        );
      }
      return ArticleWithProgress(article: article, progress: progress);
    }).toList();
  }

  Future<ArticleWithProgress?> fetchArticleById({
    required String articleId,
    required String userId,
  }) async {
    final db = await _db.database;
    final rows = await db.query(
      'articles',
      where: 'id = ?',
      whereArgs: [articleId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final article = Article.fromDb(rows.first);
    final progRows = await db.query(
      'reading_progress',
      where: 'user_id = ? AND article_id = ?',
      whereArgs: [userId, articleId],
      limit: 1,
    );
    return ArticleWithProgress(
      article: article,
      progress: progRows.isEmpty
          ? null
          : ReadingProgress.fromDb(progRows.first),
    );
  }

  Future<AdjacentArticles> fetchAdjacentArticles(String articleId) async {
    if (_orderedArticlesCache == null || _articleIndexById == null) {
      final db = await _db.database;
      final rows = await db.query(
        'articles',
        orderBy: 'published_at DESC, id ASC',
      );
      final articles = rows.map(Article.fromDb).toList(growable: false);
      _orderedArticlesCache = articles;
      _articleIndexById = {
        for (int i = 0; i < articles.length; i++) articles[i].id: i,
      };
    }
    final idx = _articleIndexById![articleId];
    if (idx == null) return const AdjacentArticles();
    final list = _orderedArticlesCache!;
    return AdjacentArticles(
      previous: idx > 0 ? list[idx - 1] : null,
      next: idx < list.length - 1 ? list[idx + 1] : null,
    );
  }

  /// Idempotent progress upsert:
  /// - Preserves monotonic `total_read_seconds` and completion status.
  /// - Increments `version` and appends a coalesced mutation to `sync_outbox`.
  /// - Updates `daily_reading_stats` rollup for Insights charts & streaks.
  Future<ReadingProgress> saveReadingProgress({
    required String userId,
    required String articleId,
    required double progressPercent,
    required double scrollOffset,
    required int lastParagraphIndex,
    int addReadSeconds = 0,
    bool markCompleted = false,
  }) async {
    final db = await _db.database;
    final now = DateTime.now().millisecondsSinceEpoch;
    final existingRows = await db.query(
      'reading_progress',
      where: 'user_id = ? AND article_id = ?',
      whereArgs: [userId, articleId],
      limit: 1,
    );

    final existing = existingRows.isEmpty
        ? null
        : ReadingProgress.fromDb(existingRows.first);

    final wasCompleted = existing?.isCompleted ?? false;
    final isCompletedNow =
        wasCompleted || markCompleted || progressPercent >= 0.95;
    final newlyCompleted = !wasCompleted && isCompletedNow;

    final clampedPercent = isCompletedNow
        ? 1.0
        : progressPercent.clamp(0.0, 1.0);
    final nextTotalSec =
        (existing?.totalReadSeconds ?? 0) + math.max<int>(0, addReadSeconds);
    final nextVersion = (existing?.version ?? 0) + 1;

    final updated = ReadingProgress(
      userId: userId,
      articleId: articleId,
      progressPercent: clampedPercent,
      scrollOffset: math.max<double>(0.0, scrollOffset),
      lastParagraphIndex: math.max<int>(0, lastParagraphIndex),
      isCompleted: isCompletedNow,
      completedAt: existing?.completedAt ?? (isCompletedNow ? now : null),
      totalReadSeconds: nextTotalSec,
      version: nextVersion,
      syncStatus: 'pending',
      updatedAt: now,
    );

    await db.insert(
      'reading_progress',
      updated.toDb(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    _db.bumpRevision();

    if (addReadSeconds > 0 || newlyCompleted) {
      await _db.recordDailyStats(
        userId: userId,
        addReadSeconds: math.max(0, addReadSeconds),
        addArticlesFinished: newlyCompleted ? 1 : 0,
      );
    }

    await _syncEngine.enqueueMutation(
      userId: userId,
      entityType: 'reading_progress',
      entityKey: articleId,
      operation: 'upsert',
      payload: updated.toSyncJson(),
      baseVersion: nextVersion,
    );

    return updated;
  }

  /// Counts consecutive calendar days with reading activity up to today (or yesterday).
  Future<int> computeReadingStreak(String userId) async {
    final db = await _db.database;
    final rows = await db.query(
      'daily_reading_stats',
      columns: ['read_date'],
      where: 'user_id = ? AND (read_seconds > 0 OR articles_finished > 0)',
      whereArgs: [userId],
      orderBy: 'read_date DESC',
      limit: 60,
    );
    if (rows.isEmpty) return 1;

    final dates = rows.map((r) => r['read_date'] as String).toSet();
    final today = DateTime.now();
    int streak = 0;

    // Allow streak to start from today, or yesterday if user just started today
    DateTime cursor = DateTime(today.year, today.month, today.day);
    if (!dates.contains(AppDatabase.formatDateKey(cursor))) {
      cursor = cursor.subtract(const Duration(days: 1));
    }

    while (dates.contains(AppDatabase.formatDateKey(cursor))) {
      streak++;
      cursor = cursor.subtract(const Duration(days: 1));
    }
    return math.max(1, streak);
  }
}
