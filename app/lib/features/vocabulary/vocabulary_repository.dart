import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../../core/db/app_database.dart';
import '../../core/db/models.dart';
import '../../core/sync/sync_engine.dart';
import 'dictionary_service.dart';
import 'sm2_scheduler.dart';

/// Offline-first Vocabulary Repository with soft-delete tombstones & sync outbox.
class VocabularyRepository {
  VocabularyRepository({
    required AppDatabase db,
    required SyncEngine syncEngine,
  }) : _db = db,
       _syncEngine = syncEngine;

  final AppDatabase _db;
  final SyncEngine _syncEngine;
  final _uuid = const Uuid();

  Future<List<VocabularyEntry>> fetchActiveVocabulary(String userId) async {
    final db = await _db.database;
    final rows = await db.rawQuery(
      '''
      SELECT v.*, COALESCE(a.title, '') AS article_title
      FROM vocabulary v
      LEFT JOIN articles a ON a.id = v.article_id
      WHERE v.user_id = ? AND v.is_deleted = 0
      ORDER BY v.created_at DESC
      ''',
      [userId],
    );
    return rows.map(VocabularyEntry.fromDb).toList();
  }

  Future<Set<String>> fetchCollectedWordsForArticle({
    required String userId,
    required String articleId,
  }) async {
    final db = await _db.database;
    final rows = await db.query(
      'vocabulary',
      columns: ['word_normalized'],
      where: 'user_id = ? AND article_id = ? AND is_deleted = 0',
      whereArgs: [userId, articleId],
    );
    return rows
        .map((r) => (r['word_normalized'] as String).toLowerCase())
        .toSet();
  }

  Future<int> countCollectedForArticle({
    required String userId,
    required String articleId,
  }) async {
    final db = await _db.database;
    final res = await db.rawQuery(
      'SELECT COUNT(*) AS cnt FROM vocabulary WHERE user_id = ? AND article_id = ? AND is_deleted = 0',
      [userId, articleId],
    );
    return (res.first['cnt'] as int?) ?? 0;
  }

  /// Idempotently collects (or re-activates a soft-deleted) vocabulary entry.
  Future<VocabularyEntry> collectWord({
    required String userId,
    required String rawWord,
    required DictionaryEntry dictEntry,
    required String articleId,
    required String articleTitle,
    required int paragraphIndex,
    required String contextSentence,
  }) async {
    final db = await _db.database;
    final normalized = DictionaryService.normalizeWord(rawWord);
    final now = DateTime.now().millisecondsSinceEpoch;

    final existingRows = await db.query(
      'vocabulary',
      where: 'user_id = ? AND word_normalized = ? AND article_id = ?',
      whereArgs: [userId, normalized, articleId],
      limit: 1,
    );

    final existing = existingRows.isEmpty
        ? null
        : VocabularyEntry.fromDb(existingRows.first);
    final nextVersion = (existing?.version ?? 0) + 1;
    final id = existing?.id ?? 'voc_${_uuid.v4().substring(0, 12)}';

    final entry = VocabularyEntry(
      id: id,
      userId: userId,
      word: rawWord,
      wordNormalized: normalized,
      phonetic: dictEntry.phonetic,
      partOfSpeech: dictEntry.partOfSpeech,
      meaningZh: dictEntry.meaningZh,
      meaningEn: dictEntry.meaningEn,
      exampleSentence: dictEntry.exampleSentence,
      articleId: articleId,
      paragraphIndex: paragraphIndex,
      contextSentence: contextSentence,
      articleTitle: articleTitle,
      isDeleted: false,
      deletedAt: null,
      version: nextVersion,
      syncStatus: 'pending',
      createdAt: existing?.createdAt ?? now,
      updatedAt: now,
      easeFactor: existing?.easeFactor ?? Sm2Scheduler.defaultEaseFactor,
      intervalDays: existing?.intervalDays ?? 0,
      reviewCount: existing?.reviewCount ?? 0,
      nextReviewAt: existing?.nextReviewAt ?? 0,
      lastReviewedAt: existing?.lastReviewedAt,
    );

    await db.insert(
      'vocabulary',
      entry.toDb(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    _db.bumpRevision();

    if (existing == null || existing.isDeleted) {
      await _db.recordDailyStats(userId: userId, addWordsCollected: 1);
    }

    await _syncEngine.enqueueMutation(
      userId: userId,
      entityType: 'vocabulary',
      entityKey: '$normalized::$articleId',
      operation: 'upsert',
      payload: entry.toDb(),
      baseVersion: nextVersion,
    );

    return entry;
  }

  /// Soft-deletes a vocabulary entry so offline deletion syncs as a tombstone.
  Future<VocabularyEntry?> softDeleteWord({
    required String userId,
    required String vocabId,
  }) async {
    final db = await _db.database;
    final rows = await db.query(
      'vocabulary',
      where: 'id = ? AND user_id = ?',
      whereArgs: [vocabId, userId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final existing = VocabularyEntry.fromDb(rows.first);
    final now = DateTime.now().millisecondsSinceEpoch;
    final nextVersion = existing.version + 1;

    final deleted = VocabularyEntry(
      id: existing.id,
      userId: existing.userId,
      word: existing.word,
      wordNormalized: existing.wordNormalized,
      phonetic: existing.phonetic,
      partOfSpeech: existing.partOfSpeech,
      meaningZh: existing.meaningZh,
      meaningEn: existing.meaningEn,
      exampleSentence: existing.exampleSentence,
      articleId: existing.articleId,
      paragraphIndex: existing.paragraphIndex,
      contextSentence: existing.contextSentence,
      isDeleted: true,
      deletedAt: now,
      version: nextVersion,
      syncStatus: 'pending',
      createdAt: existing.createdAt,
      updatedAt: now,
      easeFactor: existing.easeFactor,
      intervalDays: existing.intervalDays,
      reviewCount: existing.reviewCount,
      nextReviewAt: existing.nextReviewAt,
      lastReviewedAt: existing.lastReviewedAt,
    );

    await db.insert(
      'vocabulary',
      deleted.toDb(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    _db.bumpRevision();

    await _syncEngine.enqueueMutation(
      userId: userId,
      entityType: 'vocabulary',
      entityKey: '${existing.wordNormalized}::${existing.articleId}',
      operation: 'delete',
      payload: deleted.toDb(),
      baseVersion: nextVersion,
    );

    return deleted;
  }

  /// Restores a soft-deleted entry (used by Undo snackbar).
  Future<void> restoreWord({
    required String userId,
    required String vocabId,
  }) async {
    final db = await _db.database;
    final rows = await db.query(
      'vocabulary',
      where: 'id = ? AND user_id = ?',
      whereArgs: [vocabId, userId],
      limit: 1,
    );
    if (rows.isEmpty) return;
    final existing = VocabularyEntry.fromDb(rows.first);
    final now = DateTime.now().millisecondsSinceEpoch;
    final nextVersion = existing.version + 1;

    await db.update(
      'vocabulary',
      {
        'is_deleted': 0,
        'deleted_at': null,
        'version': nextVersion,
        'sync_status': 'pending',
        'updated_at': now,
      },
      where: 'id = ?',
      whereArgs: [vocabId],
    );
    _db.bumpRevision();

    final updatedRows = await db.query(
      'vocabulary',
      where: 'id = ?',
      whereArgs: [vocabId],
    );
    if (updatedRows.isNotEmpty) {
      await _syncEngine.enqueueMutation(
        userId: userId,
        entityType: 'vocabulary',
        entityKey: '${existing.wordNormalized}::${existing.articleId}',
        operation: 'upsert',
        payload: Map<String, dynamic>.from(updatedRows.first),
        baseVersion: nextVersion,
      );
    }
  }

  Future<void> removeWordByArticle({
    required String userId,
    required String wordNormalized,
    required String articleId,
  }) async {
    final db = await _db.database;
    final rows = await db.query(
      'vocabulary',
      columns: ['id'],
      where:
          'user_id = ? AND word_normalized = ? AND article_id = ? AND is_deleted = 0',
      whereArgs: [userId, wordNormalized.toLowerCase(), articleId],
      limit: 1,
    );
    if (rows.isNotEmpty) {
      await softDeleteWord(userId: userId, vocabId: rows.first['id'] as String);
    }
  }

  /// Applies an SM-2 flashcard rating to [entry], persists scheduling fields in
  /// SQLite v5, and enqueues an outbox update for cross-device sync.
  Future<VocabularyEntry> recordReview({
    required String userId,
    required VocabularyEntry entry,
    required Sm2Rating rating,
    DateTime? now,
  }) async {
    final db = await _db.database;
    final currentTime = now ?? DateTime.now();
    final nowMs = currentTime.millisecondsSinceEpoch;
    final sched = Sm2Scheduler.schedule(
      easeFactor: entry.easeFactor,
      intervalDays: entry.intervalDays,
      reviewCount: entry.reviewCount,
      rating: rating,
      now: currentTime,
    );
    final nextVersion = entry.version + 1;
    final updated = entry.copyWith(
      version: nextVersion,
      syncStatus: 'pending',
      updatedAt: nowMs,
      easeFactor: sched.easeFactor,
      intervalDays: sched.intervalDays,
      reviewCount: sched.reviewCount,
      nextReviewAt: sched.nextReviewAt,
      lastReviewedAt: nowMs,
    );

    await db.update(
      'vocabulary',
      {
        'ease_factor': updated.easeFactor,
        'interval_days': updated.intervalDays,
        'review_count': updated.reviewCount,
        'next_review_at': updated.nextReviewAt,
        'last_reviewed_at': updated.lastReviewedAt,
        'version': updated.version,
        'sync_status': 'pending',
        'updated_at': nowMs,
      },
      where: 'id = ? AND user_id = ?',
      whereArgs: [entry.id, userId],
    );
    _db.bumpRevision();

    await _syncEngine.enqueueMutation(
      userId: userId,
      entityType: 'vocabulary',
      entityKey: '${entry.wordNormalized}::${entry.articleId}',
      operation: 'upsert',
      payload: updated.toDb(),
      baseVersion: nextVersion,
    );
    return updated;
  }
}
