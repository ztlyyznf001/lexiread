import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../core/analytics/analytics_schema.dart';
import '../../core/analytics/analytics_service.dart';
import '../../core/db/models.dart';
import '../../core/network/network_state.dart';
import '../../core/sync/sync_engine.dart';
import 'article_repository.dart';

class ArticleListState {
  const ArticleListState({
    this.category = 'all',
    this.difficulty = 'all',
    this.items = const [],
    this.isInitialLoading = true,
    this.isLoadingMore = false,
    this.hasMore = true,
    this.listSessionId = 'lst_init',
    this.filterEpoch = 0,
    this.errorMessage,
  });

  final String category;
  final String difficulty;
  final List<ArticleWithProgress> items;
  final bool isInitialLoading;
  final bool isLoadingMore;
  final bool hasMore;
  final String listSessionId;
  final int filterEpoch;
  final String? errorMessage;

  ArticleListState copyWith({
    String? category,
    String? difficulty,
    List<ArticleWithProgress>? items,
    bool? isInitialLoading,
    bool? isLoadingMore,
    bool? hasMore,
    String? listSessionId,
    int? filterEpoch,
    String? errorMessage,
    bool clearError = false,
  }) {
    return ArticleListState(
      category: category ?? this.category,
      difficulty: difficulty ?? this.difficulty,
      items: items ?? this.items,
      isInitialLoading: isInitialLoading ?? this.isInitialLoading,
      isLoadingMore: isLoadingMore ?? this.isLoadingMore,
      hasMore: hasMore ?? this.hasMore,
      listSessionId: listSessionId ?? this.listSessionId,
      filterEpoch: filterEpoch ?? this.filterEpoch,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

class ArticleListNotifier extends StateNotifier<ArticleListState> {
  ArticleListNotifier({
    required ArticleRepository repo,
    required AnalyticsService analytics,
    required SyncEngine syncEngine,
    required NetworkConfigState Function() readNetwork,
    required String? Function() readUserId,
    required String? Function() readToken,
  })  : _repo = repo,
        _analytics = analytics,
        _syncEngine = syncEngine,
        _readNetwork = readNetwork,
        _readUserId = readUserId,
        _readToken = readToken,
        super(const ArticleListState());

  static const int _pageSize = 8;

  final ArticleRepository _repo;
  final AnalyticsService _analytics;
  final SyncEngine _syncEngine;
  final NetworkConfigState Function() _readNetwork;
  final String? Function() _readUserId;
  final String? Function() _readToken;
  final _uuid = const Uuid();

  Future<void> loadInitial({bool showBriefSkeleton = false}) async {
    final userId = _readUserId();
    if (userId == null) return;

    final newSession = 'lst_${_uuid.v4().substring(0, 8)}';
    if (showBriefSkeleton || state.items.isEmpty) {
      state = state.copyWith(
        isInitialLoading: true,
        clearError: true,
        listSessionId: newSession,
      );
      if (showBriefSkeleton) {
        // Brief intentional shimmer reveal so skeleton transition is visible & smooth
        await Future<void>.delayed(const Duration(milliseconds: 220));
      }
    }

    try {
      final sw = Stopwatch()..start();
      final page = await _repo.fetchArticlesPage(
        userId: userId,
        category: state.category,
        difficulty: state.difficulty,
        limit: _pageSize,
        offset: 0,
      );
      sw.stop();

      final net = _readNetwork();
      if (net.isOffline && page.isNotEmpty) {
        _analytics.track(AnalyticsEventName.offlineCacheHit, {
          'resource_type': 'article_list',
          'article_id': page.first.article.id,
          'network_status': net.effectiveNetworkType,
          'query_ms': sw.elapsedMilliseconds,
        });
      }

      state = state.copyWith(
        items: page,
        isInitialLoading: false,
        hasMore: page.length >= _pageSize,
        listSessionId: newSession,
        filterEpoch: state.filterEpoch + 1,
      );
    } catch (e) {
      state = state.copyWith(
        isInitialLoading: false,
        errorMessage: '加载文章失败：$e',
      );
    }
  }

  Future<void> loadMore() async {
    if (state.isLoadingMore || !state.hasMore || state.isInitialLoading) return;
    final userId = _readUserId();
    if (userId == null) return;

    state = state.copyWith(isLoadingMore: true);
    try {
      final nextPage = await _repo.fetchArticlesPage(
        userId: userId,
        category: state.category,
        difficulty: state.difficulty,
        limit: _pageSize,
        offset: state.items.length,
      );
      state = state.copyWith(
        items: [...state.items, ...nextPage],
        isLoadingMore: false,
        hasMore: nextPage.length >= _pageSize,
      );
    } catch (_) {
      state = state.copyWith(isLoadingMore: false);
    }
  }

  Future<void> selectCategory(String nextCategory) async {
    if (nextCategory == state.category) return;
    final prev = state.category;
    state = state.copyWith(category: nextCategory);
    await loadInitial(showBriefSkeleton: true);
    _analytics.track(AnalyticsEventName.categorySwitch, {
      'from_category': prev,
      'to_category': nextCategory,
      'difficulty_filter': state.difficulty,
      'result_count': state.items.length,
    });
  }

  Future<void> selectDifficulty(String nextDifficulty) async {
    if (nextDifficulty == state.difficulty) return;
    state = state.copyWith(difficulty: nextDifficulty);
    await loadInitial(showBriefSkeleton: true);
    _analytics.track(AnalyticsEventName.categorySwitch, {
      'from_category': state.category,
      'to_category': state.category,
      'difficulty_filter': nextDifficulty,
      'result_count': state.items.length,
    });
  }

  Future<SyncResult> refresh() async {
    final userId = _readUserId();
    if (userId == null) {
      return SyncResult(
        success: false,
        pushedCount: 0,
        pulledCount: 0,
        conflictsResolved: 0,
        timestamp: DateTime.now(),
        mode: 'unauthenticated',
      );
    }
    final res = await _syncEngine.syncNow(
      userId: userId,
      accessToken: _readToken(),
    );
    await _analytics.flushBatch();
    await loadInitial(showBriefSkeleton: false);
    return res;
  }

  /// Refreshes a single article card's progress smoothly without resetting scroll or stagger.
  Future<void> refreshSingleArticle(String articleId) async {
    final userId = _readUserId();
    if (userId == null) return;
    final fresh = await _repo.fetchArticleById(
      articleId: articleId,
      userId: userId,
    );
    if (fresh == null) return;
    final idx = state.items.indexWhere((e) => e.article.id == articleId);
    if (idx < 0) return;
    final updated = [...state.items];
    updated[idx] = fresh;
    state = state.copyWith(items: updated);
  }
}
