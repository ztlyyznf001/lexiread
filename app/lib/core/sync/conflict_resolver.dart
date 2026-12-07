import 'dart:math' as math;

import '../db/models.dart';

/// Deterministic conflict resolution strategies for offline-first sync.
class ConflictResolver {
  /// Merges local and remote [ReadingProgress] using hybrid semantic + LWW rules:
  /// - `totalReadSeconds`: monotonic `max(local, remote)` so reading time never regresses.
  /// - `isCompleted`: logical OR (`local || remote`) so completion is never lost.
  /// - `progressPercent` / `scrollOffset` / `lastParagraphIndex`: Last-Write-Wins by `updatedAt`
  ///   (if completed, progressPercent is pinned to 1.0).
  /// - `version`: `max(local.version, remote.version) + 1`.
  static ReadingProgress mergeReadingProgress({
    required ReadingProgress local,
    required ReadingProgress remote,
  }) {
    final localWins = local.updatedAt >= remote.updatedAt;
    final winner = localWins ? local : remote;
    final completed = local.isCompleted || remote.isCompleted;
    final earliestCompletedAt = _minNullable(
      local.completedAt,
      remote.completedAt,
    );
    final mergedSeconds = math.max(
      local.totalReadSeconds,
      remote.totalReadSeconds,
    );
    final mergedVersion = math.max(local.version, remote.version) + 1;

    return ReadingProgress(
      userId: local.userId,
      articleId: local.articleId,
      progressPercent: completed ? 1.0 : winner.progressPercent,
      scrollOffset: winner.scrollOffset,
      lastParagraphIndex: winner.lastParagraphIndex,
      isCompleted: completed,
      completedAt: completed ? earliestCompletedAt : null,
      totalReadSeconds: mergedSeconds,
      version: mergedVersion,
      syncStatus: 'synced',
      updatedAt: math.max(local.updatedAt, remote.updatedAt),
    );
  }

  /// Merges local and remote [VocabularyEntry] via LWW (`updatedAt`) with tombstone preservation:
  /// soft-deleted entries (`isDeleted = true`) remain deleted if their `updatedAt` is newer,
  /// preventing stale offline clients from resurrecting deleted words.
  static VocabularyEntry mergeVocabulary({
    required VocabularyEntry local,
    required VocabularyEntry remote,
  }) {
    final localWins = local.updatedAt >= remote.updatedAt;
    final winner = localWins ? local : remote;
    final mergedVersion = math.max(local.version, remote.version) + 1;

    return VocabularyEntry(
      id: winner.id,
      userId: winner.userId,
      word: winner.word,
      wordNormalized: winner.wordNormalized,
      phonetic: winner.phonetic,
      partOfSpeech: winner.partOfSpeech,
      meaningZh: winner.meaningZh,
      meaningEn: winner.meaningEn,
      exampleSentence: winner.exampleSentence,
      articleId: winner.articleId,
      paragraphIndex: winner.paragraphIndex,
      contextSentence: winner.contextSentence,
      articleTitle: winner.articleTitle.isNotEmpty
          ? winner.articleTitle
          : (localWins ? remote.articleTitle : local.articleTitle),
      isDeleted: winner.isDeleted,
      deletedAt: winner.deletedAt,
      version: mergedVersion,
      syncStatus: 'synced',
      createdAt: math.min(local.createdAt, remote.createdAt),
      updatedAt: math.max(local.updatedAt, remote.updatedAt),
    );
  }

  static int? _minNullable(int? a, int? b) {
    if (a == null) return b;
    if (b == null) return a;
    return math.min(a, b);
  }
}
