import 'dart:convert';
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

class ArticleSearchHit {
  const ArticleSearchHit({
    required this.item,
    required this.matchedSnippet,
    required this.matchedParagraphIndex,
  });

  final ArticleWithProgress item;
  final String matchedSnippet;
  final int? matchedParagraphIndex;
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

  /// Offline FTS5 full-text search ranked by BM25 across title, subtitle, summary, and body.
  Future<List<ArticleSearchHit>> searchArticles({
    required String userId,
    required String rawQuery,
    int limit = 20,
  }) async {
    final trimmed = rawQuery.trim();
    if (trimmed.isEmpty) return const [];

    final db = await _db.database;
    // Sanitize tokens for safe FTS5 prefix matching (`term1* term2*`)
    final terms = trimmed
        .split(RegExp(r'\s+'))
        .map((t) => t.replaceAll(RegExp(r'[^a-zA-Z0-9\u4e00-\u9fff-]'), ''))
        .where((t) => t.isNotEmpty)
        .toList();
    if (terms.isEmpty) return const [];

    final ftsQuery = terms.map((t) => '"$t"*').join(' AND ');
    List<Map<String, Object?>> rows;
    try {
      rows = await db.rawQuery(
        '''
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
        FROM articles_fts f
        JOIN articles a ON a.id = f.article_id
        LEFT JOIN reading_progress p
          ON p.article_id = a.id AND p.user_id = ?
        WHERE articles_fts MATCH ?
        ORDER BY bm25(articles_fts, 4.0, 2.0, 2.0, 1.0)
        LIMIT ?
        ''',
        [userId, ftsQuery, limit],
      );
    } catch (_) {
      final likePattern = '%$trimmed%';
      rows = await db.rawQuery(
        '''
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
        WHERE a.title LIKE ? OR a.summary LIKE ? OR a.paragraphs_json LIKE ?
        ORDER BY a.published_at DESC
        LIMIT ?
        ''',
        [userId, likePattern, likePattern, likePattern, limit],
      );
    }

    final lowerTerms = terms.map((t) => t.toLowerCase()).toList();
    return rows
        .map((row) {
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

          int? matchedParaIdx;
          String snippet = article.summary;
          for (int i = 0; i < article.paragraphs.length; i++) {
            final lowerPara = article.paragraphs[i].toLowerCase();
            if (lowerTerms.any(lowerPara.contains)) {
              matchedParaIdx = i;
              snippet = article.paragraphs[i];
              break;
            }
          }

          return ArticleSearchHit(
            item: ArticleWithProgress(article: article, progress: progress),
            matchedSnippet: snippet,
            matchedParagraphIndex: matchedParaIdx,
          );
        })
        .toList(growable: false);
  }

  Future<List<String>> fetchSearchHistory(
    String userId, {
    int limit = 12,
  }) async {
    final db = await _db.database;
    final rows = await db.query(
      'search_history',
      columns: ['query'],
      where: 'user_id = ?',
      whereArgs: [userId],
      orderBy: 'searched_at DESC',
      limit: limit,
    );
    return rows.map((r) => r['query'] as String).toList(growable: false);
  }

  Future<void> recordSearchQuery(String userId, String rawQuery) async {
    final q = rawQuery.trim();
    if (q.isEmpty) return;
    final db = await _db.database;
    await db.insert('search_history', {
      'user_id': userId,
      'query': q,
      'searched_at': DateTime.now().millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> deleteSearchQuery(String userId, String query) async {
    final db = await _db.database;
    await db.delete(
      'search_history',
      where: 'user_id = ? AND query = ?',
      whereArgs: [userId, query],
    );
  }

  Future<void> clearSearchHistory(String userId) async {
    final db = await _db.database;
    await db.delete(
      'search_history',
      where: 'user_id = ?',
      whereArgs: [userId],
    );
  }

  /// Persists a user-imported custom English article into SQLite + FTS5 index
  /// so it is immediately readable offline and discoverable via full-text search.
  Future<Article> importCustomArticle({
    required String title,
    required String category,
    required String difficulty,
    required String summary,
    required List<String> paragraphs,
    required int wordCount,
    required int estimatedMinutes,
    String author = 'My Import',
  }) async {
    final db = await _db.database;
    final now = DateTime.now();
    final id = 'art_custom_${now.millisecondsSinceEpoch}';
    final coverAsset = switch (category) {
      'business' => 'assets/covers/cover_07.png',
      'culture' => 'assets/covers/cover_13.png',
      'daily' => 'assets/covers/cover_19.png',
      _ => 'assets/covers/cover_01.png',
    };
    final publishedAt = now.toIso8601String();
    final subtitle = summary.isNotEmpty
        ? summary
        : 'Custom imported English passage ($difficulty · $wordCount words)';

    final article = Article(
      id: id,
      title: title.trim(),
      subtitle: subtitle,
      summary: summary.trim().isNotEmpty ? summary.trim() : subtitle,
      category: category,
      difficulty: difficulty,
      coverAsset: coverAsset,
      author: author,
      wordCount: wordCount,
      estimatedMinutes: estimatedMinutes,
      paragraphs: paragraphs,
      isCached: true,
      publishedAt: publishedAt,
      updatedAt: now.millisecondsSinceEpoch,
    );

    await db.transaction((txn) async {
      await txn.insert('articles', {
        'id': article.id,
        'title': article.title,
        'subtitle': article.subtitle,
        'summary': article.summary,
        'category': article.category,
        'difficulty': article.difficulty,
        'cover_asset': article.coverAsset,
        'author': article.author,
        'word_count': article.wordCount,
        'estimated_minutes': article.estimatedMinutes,
        'paragraphs_json': jsonEncode(article.paragraphs),
        'is_cached': 1,
        'published_at': article.publishedAt,
        'updated_at': now.millisecondsSinceEpoch,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await _db.upsertArticleFts(
        txn,
        articleId: article.id,
        title: article.title,
        subtitle: article.subtitle,
        summary: article.summary,
        paragraphs: article.paragraphs,
      );
    });

    invalidateCatalogCache();
    _db.bumpRevision();
    return article;
  }

  /// Updates article CEFR difficulty & executive summary after GLM enrichment.
  Future<void> updateArticleAiMetadata({
    required String articleId,
    required String difficulty,
    required String summary,
  }) async {
    final db = await _db.database;
    final rows = await db.query(
      'articles',
      where: 'id = ?',
      whereArgs: [articleId],
      limit: 1,
    );
    if (rows.isEmpty) return;
    final existing = Article.fromDb(rows.first);
    await db.transaction((txn) async {
      await txn.update(
        'articles',
        {
          'difficulty': difficulty,
          'summary': summary,
          'updated_at': DateTime.now().millisecondsSinceEpoch,
        },
        where: 'id = ?',
        whereArgs: [articleId],
      );
      await _db.upsertArticleFts(
        txn,
        articleId: existing.id,
        title: existing.title,
        subtitle: existing.subtitle,
        summary: summary,
        paragraphs: existing.paragraphs,
      );
    });
    invalidateCatalogCache();
    _db.bumpRevision();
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
