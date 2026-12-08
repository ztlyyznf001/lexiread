import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/analytics/analytics_schema.dart';
import '../../core/analytics/analytics_service.dart';
import '../../core/db/models.dart';
import 'sm2_scheduler.dart';
import 'vocabulary_repository.dart';

class VocabularyState {
  const VocabularyState({this.items = const [], this.isLoading = true});

  final List<VocabularyEntry> items;
  final bool isLoading;

  List<VocabularyEntry> get dueItems {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final list = items.where((e) => e.isDueForReview(nowMs)).toList();
    list.sort((a, b) => a.nextReviewAt.compareTo(b.nextReviewAt));
    return list;
  }

  int get dueCount => dueItems.length;
  int get masteredCount => items.where((e) => e.isMastered).length;

  VocabularyState copyWith({List<VocabularyEntry>? items, bool? isLoading}) {
    return VocabularyState(
      items: items ?? this.items,
      isLoading: isLoading ?? this.isLoading,
    );
  }
}

class VocabularyNotifier extends StateNotifier<VocabularyState> {
  VocabularyNotifier({
    required VocabularyRepository repo,
    required AnalyticsService analytics,
    required String? Function() readUserId,
  }) : _repo = repo,
       _analytics = analytics,
       _readUserId = readUserId,
       super(const VocabularyState());

  final VocabularyRepository _repo;
  final AnalyticsService _analytics;
  final String? Function() _readUserId;

  Future<void> load() async {
    final userId = _readUserId();
    if (userId == null) {
      state = const VocabularyState(items: [], isLoading: false);
      return;
    }
    final list = await _repo.fetchActiveVocabulary(userId);
    state = VocabularyState(items: list, isLoading: false);
  }

  Future<void> collectWord({
    required String rawWord,
    required DictionaryEntry dictEntry,
    required String articleId,
    required String articleTitle,
    required int paragraphIndex,
    required String contextSentence,
  }) async {
    final userId = _readUserId();
    if (userId == null) return;
    await _repo.collectWord(
      userId: userId,
      rawWord: rawWord,
      dictEntry: dictEntry,
      articleId: articleId,
      articleTitle: articleTitle,
      paragraphIndex: paragraphIndex,
      contextSentence: contextSentence,
    );
    await load();
    _analytics.track(AnalyticsEventName.wordCollect, {
      'article_id': articleId,
      'word': rawWord.toLowerCase(),
      'action': 'collect',
      'vocab_total_count': state.items.length,
      'paragraph_index': paragraphIndex,
    });
  }

  Future<VocabularyEntry?> deleteWord(VocabularyEntry entry) async {
    final userId = _readUserId();
    if (userId == null) return null;
    final deleted = await _repo.softDeleteWord(
      userId: userId,
      vocabId: entry.id,
    );
    await load();
    _analytics.track(AnalyticsEventName.wordCollect, {
      'article_id': entry.articleId,
      'word': entry.wordNormalized,
      'action': 'remove',
      'vocab_total_count': state.items.length,
      'paragraph_index': entry.paragraphIndex,
    });
    return deleted;
  }

  Future<void> removeWordInArticle({
    required String wordNormalized,
    required String articleId,
    required int paragraphIndex,
  }) async {
    final userId = _readUserId();
    if (userId == null) return;
    await _repo.removeWordByArticle(
      userId: userId,
      wordNormalized: wordNormalized,
      articleId: articleId,
    );
    await load();
    _analytics.track(AnalyticsEventName.wordCollect, {
      'article_id': articleId,
      'word': wordNormalized,
      'action': 'remove',
      'vocab_total_count': state.items.length,
      'paragraph_index': paragraphIndex,
    });
  }

  Future<void> restoreWord(String vocabId) async {
    final userId = _readUserId();
    if (userId == null) return;
    await _repo.restoreWord(userId: userId, vocabId: vocabId);
    await load();
  }

  Future<VocabularyEntry?> recordReview({
    required VocabularyEntry entry,
    required Sm2Rating rating,
    int responseMs = 0,
  }) async {
    final userId = _readUserId();
    if (userId == null) return null;
    final updated = await _repo.recordReview(
      userId: userId,
      entry: entry,
      rating: rating,
    );
    await load();
    _analytics.track(AnalyticsEventName.vocabReview, {
      'word': updated.wordNormalized,
      'rating': rating.wireName,
      'interval_days': updated.intervalDays,
      'new_interval_days': updated.intervalDays,
      'review_count': updated.reviewCount,
      'ease_factor': updated.easeFactor,
      'response_ms': responseMs,
      'article_id': updated.articleId,
    });
    return updated;
  }
}
