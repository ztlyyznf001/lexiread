import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/ai/ai_models.dart';
import '../../core/analytics/analytics_rules.dart';
import '../../core/analytics/analytics_schema.dart';
import '../../core/analytics/analytics_service.dart';
import '../../core/db/models.dart';
import '../../core/speech/offline_tts_service.dart';
import '../../core/widgets/celebration_overlay.dart';
import '../../core/widgets/interactive_hero_route.dart';
import '../articles/article_repository.dart';
import '../vocabulary/dictionary_service.dart';
import '../vocabulary/word_lookup_sheet.dart';
import 'article_ai_sheet.dart';
import 'reader_settings_sheet.dart';
import 'share_excerpt_sheet.dart';

/// Pre-tokenized segment of an English paragraph so regex scanning happens ONCE
/// per article load rather than on every scroll frame.
class _ParagraphToken {
  const _ParagraphToken({required this.text, this.normalizedWord});

  final String text;
  final String? normalizedWord;

  bool get isWord => normalizedWord != null && normalizedWord!.isNotEmpty;
}

final _kWordTokenRegex = RegExp(r"([A-Za-z][A-Za-z'-]*)|([^A-Za-z]+)");

List<_ParagraphToken> _tokenizeParagraph(String paragraph) {
  final tokens = <_ParagraphToken>[];
  for (final match in _kWordTokenRegex.allMatches(paragraph)) {
    final word = match.group(1);
    if (word != null) {
      tokens.add(
        _ParagraphToken(
          text: word,
          normalizedWord: DictionaryService.normalizeWord(word),
        ),
      );
    } else {
      final nonWord = match.group(2);
      if (nonWord != null) {
        tokens.add(_ParagraphToken(text: nonWord));
      }
    }
  }
  return tokens;
}

/// High-performance immersive editorial English article reader:
/// - Zero full-page `setState` during scrolling (`ValueNotifier` isolates progress bar)
/// - Pre-tokenized paragraphs rendered lazily via `SliverList.builder` with memoized
///   `LongPressGestureRecognizer` instances per paragraph
/// - Shared-element Hero cover + headline (paired with [InteractiveHeroPageRoute])
/// - Exact reading position persistence & crash-safe lifecycle flush
class ReaderScreen extends ConsumerStatefulWidget {
  const ReaderScreen({
    super.key,
    required this.articleId,
    this.initialArticle,
    this.source = 'list',
    this.highlightParagraphIndex,
    this.highlightWord,
  });

  final String articleId;
  final Article? initialArticle;
  final String source;
  final int? highlightParagraphIndex;
  final String? highlightWord;

  @override
  ConsumerState<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends ConsumerState<ReaderScreen>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  final _scrollCtrl = ScrollController();
  final _dwellMeter = ReadingDwellMeter();
  final List<GlobalKey> _paragraphKeys = [];

  // Isolated notifiers so scrolling at 60/120fps NEVER rebuilds paragraphs!
  final ValueNotifier<double> _progressNotifier = ValueNotifier<double>(0.0);
  final ValueNotifier<bool> _completedNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<String?> _activeWordNotifier = ValueNotifier<String?>(
    null,
  );

  Article? _article;
  List<List<_ParagraphToken>> _tokenizedParagraphs = const [];
  ReadingProgress? _progress;
  AdjacentArticles _adjacent = const AdjacentArticles();
  Set<String> _collectedWords = {};

  // Cached references so dispose() can flush SQLite safely without touching disposed `ref`
  String? _cachedUserId;
  ArticleRepository? _cachedArticleRepo;
  AnalyticsService? _cachedAnalytics;
  OfflineTtsService? _cachedTts;
  ReaderPreferences _cachedPrefs = const ReaderPreferences();

  // Offline paragraph-by-paragraph audio player state
  bool _audioDockVisible = false;
  bool _isAudioPlaying = false;
  int _audioParagraphIndex = 0;
  double _audioSpeed = 1.0;
  Timer? _audioAdvanceTimer;
  DateTime? _audioStartedAt;
  int _audioParagraphsPlayed = 0;

  // Inline paragraph bilingual translation state
  final Map<int, AiParagraphTranslation> _paragraphTranslations = {};
  final Set<int> _expandedTranslations = {};
  final Set<int> _loadingTranslations = {};
  bool _bilingualAllMode = false;

  int _lastParagraphIndex = 0;
  int? _dynamicHighlightParagraph;
  bool _celebrationShown = false;
  bool _isRestoringPosition = false;
  String? _restoredBannerText;
  DateTime _lastParagraphEstimateAt = DateTime.fromMillisecondsSinceEpoch(0);

  Timer? _scrollSaveDebounce;
  Timer? _periodicPersistTimer;
  Timer? _restoredBannerTimer;

  late final AnimationController _contentIntroCtrl;
  late final Animation<double> _contentFade;
  late final Animation<Offset> _contentSlide;
  late final AnimationController _jumpHighlightCtrl;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _article = widget.initialArticle;
    if (_article != null) {
      _tokenizedParagraphs = _article!.paragraphs
          .map(_tokenizeParagraph)
          .toList(growable: false);
      _paragraphKeys.addAll(
        List.generate(_article!.paragraphs.length, (_) => GlobalKey()),
      );
    }
    _cachedUserId = ref.read(authProvider).user?.id;
    _cachedArticleRepo = ref.read(articleRepositoryProvider);
    _cachedAnalytics = ref.read(analyticsServiceProvider);
    _cachedTts = ref.read(offlineTtsServiceProvider);
    _cachedPrefs = ref.read(readerPreferencesProvider);

    // First-screen content entrance animation (#2): fade + subtle upward shift
    _contentIntroCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 340),
    );
    _contentFade = CurvedAnimation(
      parent: _contentIntroCtrl,
      curve: Curves.easeOutCubic,
    );
    _contentSlide =
        Tween<Offset>(begin: const Offset(0, 0.045), end: Offset.zero).animate(
          CurvedAnimation(
            parent: _contentIntroCtrl,
            curve: Curves.easeOutQuart,
          ),
        );

    _jumpHighlightCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    );

    _scrollCtrl.addListener(_handleScroll);
    _bootstrapReader();

    // Crash-safe periodic local flush every 2.5s while reading
    _periodicPersistTimer = Timer.periodic(
      const Duration(milliseconds: 2500),
      (_) => _flushProgressAndDwell(reason: 'periodic_checkpoint'),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scrollSaveDebounce?.cancel();
    _periodicPersistTimer?.cancel();
    _restoredBannerTimer?.cancel();
    _stopAudioPlayback(emitTelemetry: true, updateState: false);
    _flushProgressAndDwell(reason: 'exit_reader', keepRunning: false);
    _scrollCtrl.removeListener(_handleScroll);
    _scrollCtrl.dispose();
    _progressNotifier.dispose();
    _completedNotifier.dispose();
    _activeWordNotifier.dispose();
    _contentIntroCtrl.dispose();
    _jumpHighlightCtrl.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final now = DateTime.now();
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _flushProgressAndDwell(reason: 'app_backgrounded', keepRunning: false);
      _dwellMeter.pause(now);
    } else if (state == AppLifecycleState.resumed) {
      _dwellMeter.resume(now);
    }
  }

  Future<void> _bootstrapReader() async {
    final userId = _cachedUserId;
    if (userId == null) return;

    final repo = ref.read(articleRepositoryProvider);
    final vocabRepo = ref.read(vocabularyRepositoryProvider);
    final dictService = ref.read(dictionaryServiceProvider);
    final analytics = ref.read(analyticsServiceProvider);
    final net = ref.read(networkProvider);

    final sw = Stopwatch()..start();
    // Parallelize independent local SQLite & dictionary loads instead of 4 sequential awaits
    final results = await Future.wait<dynamic>([
      repo.fetchArticleById(articleId: widget.articleId, userId: userId),
      repo.fetchAdjacentArticles(widget.articleId),
      vocabRepo.fetchCollectedWordsForArticle(
        userId: userId,
        articleId: widget.articleId,
      ),
      dictService.ensureLoaded(),
    ]);
    sw.stop();

    final fetched = results[0] as ArticleWithProgress?;
    final adj = results[1] as AdjacentArticles;
    final savedWords = results[2] as Set<String>;

    if (!mounted || fetched == null) return;

    final shouldRetokenize =
        _article == null ||
        _article!.id != fetched.article.id ||
        _tokenizedParagraphs.isEmpty;
    if (shouldRetokenize) {
      _tokenizedParagraphs = fetched.article.paragraphs
          .map(_tokenizeParagraph)
          .toList(growable: false);
      _paragraphKeys
        ..clear()
        ..addAll(
          List.generate(fetched.article.paragraphs.length, (_) => GlobalKey()),
        );
    }

    final savedProg = fetched.progress;
    final isDone = savedProg?.isCompleted ?? false;
    _progressNotifier.value = savedProg?.progressPercent ?? 0.0;
    _completedNotifier.value = isDone;

    setState(() {
      _article = fetched.article;
      _progress = savedProg;
      _adjacent = adj;
      _collectedWords = savedWords;
      _lastParagraphIndex = savedProg?.lastParagraphIndex ?? 0;
      _celebrationShown = isDone;
    });

    _dwellMeter.start(
      DateTime.now(),
      initialDepth: savedProg?.progressPercent ?? 0.0,
    );

    analytics.track(AnalyticsEventName.articleOpen, {
      'article_id': fetched.article.id,
      'category': fetched.article.category,
      'difficulty': fetched.article.difficulty,
      'source': widget.source,
      'is_offline_hit': fetched.article.isCached,
      if (savedProg != null)
        'resume_percent': (savedProg.progressPercent * 100).round(),
      if (widget.highlightParagraphIndex != null)
        'target_paragraph': widget.highlightParagraphIndex,
    });

    if (net.isOffline) {
      analytics.track(AnalyticsEventName.offlineCacheHit, {
        'resource_type': 'article_detail',
        'article_id': fetched.article.id,
        'network_status': net.effectiveNetworkType,
        'query_ms': sw.elapsedMilliseconds,
      });
    }

    Future<void>.delayed(const Duration(milliseconds: 90), () {
      if (mounted) _contentIntroCtrl.forward();
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      Future<void>.delayed(const Duration(milliseconds: 160), () {
        if (!mounted) return;
        _restoreOrJumpPosition();
      });
    });
  }

  Future<void> _restoreOrJumpPosition() async {
    if (!_scrollCtrl.hasClients) return;

    final targetIdx = widget.highlightParagraphIndex;
    if (targetIdx != null &&
        targetIdx >= 0 &&
        targetIdx < _paragraphKeys.length) {
      // Ensure lazy SliverList scrolls near target paragraph first if off-screen
      if (_paragraphKeys[targetIdx].currentContext == null &&
          _article != null &&
          _article!.paragraphs.isNotEmpty) {
        final approxRatio = (targetIdx / _article!.paragraphs.length).clamp(
          0.0,
          1.0,
        );
        final approxOffset =
            (_scrollCtrl.position.maxScrollExtent * approxRatio).clamp(
              0.0,
              _scrollCtrl.position.maxScrollExtent,
            );
        _scrollCtrl.jumpTo(approxOffset);
        await Future<void>.delayed(const Duration(milliseconds: 32));
      }
      final ctx = _paragraphKeys[targetIdx].currentContext;
      if (ctx != null && ctx.mounted) {
        _isRestoringPosition = true;
        await Scrollable.ensureVisible(
          ctx,
          alignment: 0.25,
          duration: const Duration(milliseconds: 480),
          curve: Curves.easeOutCubic,
        );
        _isRestoringPosition = false;
        if (mounted) {
          _jumpHighlightCtrl.forward(from: 0.0);
          _showTransientBanner('已定位至生词原文第 ${targetIdx + 1} 段');
        }
        return;
      }
    }

    final saved = _progress;
    if (saved != null && saved.progressPercent > 0.03 && !saved.isCompleted) {
      _isRestoringPosition = true;
      final maxExtent = _scrollCtrl.position.maxScrollExtent;
      double targetOffset = saved.scrollOffset.clamp(0.0, maxExtent);
      if (targetOffset < 20 && saved.progressPercent > 0.05 && maxExtent > 0) {
        targetOffset = (maxExtent * saved.progressPercent).clamp(
          0.0,
          maxExtent,
        );
      }
      if (targetOffset > 0) {
        await _scrollCtrl.animateTo(
          targetOffset,
          duration: const Duration(milliseconds: 420),
          curve: Curves.easeOutCubic,
        );
        if (mounted) {
          _showTransientBanner(
            '已恢复上次阅读位置 · ${(saved.progressPercent * 100).round()}%',
          );
        }
      }
      _isRestoringPosition = false;
    }
  }

  void _showTransientBanner(String text) {
    _restoredBannerTimer?.cancel();
    setState(() => _restoredBannerText = text);
    _restoredBannerTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _restoredBannerText = null);
    });
  }

  void _handleScroll() {
    if (_isRestoringPosition || !_scrollCtrl.hasClients || _article == null) {
      return;
    }
    final pos = _scrollCtrl.position;
    final maxExtent = pos.maxScrollExtent;
    final ratio = maxExtent <= 0
        ? 1.0
        : (pos.pixels / maxExtent).clamp(0.0, 1.0);
    final now = DateTime.now();

    _dwellMeter.onScroll(now, ratio);

    // Update isolated ValueNotifier only (0 paragraph rebuilds during scrolling!)
    final targetProgress = _completedNotifier.value ? 1.0 : ratio;
    if ((targetProgress - _progressNotifier.value).abs() >= 0.005) {
      _progressNotifier.value = targetProgress;
    }

    // Throttle expensive RenderBox paragraph-index lookup to every 200ms
    if (now.difference(_lastParagraphEstimateAt).inMilliseconds >= 200) {
      _lastParagraphEstimateAt = now;
      _lastParagraphIndex = _estimateCurrentParagraph(ratio);
    }

    if (!_completedNotifier.value && ratio >= 0.95) {
      _completeArticle(trigger: 'scroll_bottom');
    }

    _scrollSaveDebounce?.cancel();
    _scrollSaveDebounce = Timer(const Duration(milliseconds: 350), () {
      _lastParagraphIndex = _estimateCurrentParagraph(ratio);
      _flushProgressAndDwell(reason: 'scroll_settled');
    });
  }

  int _estimateCurrentParagraph(double ratio) {
    final count = _article?.paragraphs.length ?? 1;
    for (int i = 0; i < _paragraphKeys.length; i++) {
      final ctx = _paragraphKeys[i].currentContext;
      if (ctx == null) continue;
      final rb = ctx.findRenderObject();
      if (rb is RenderBox && rb.hasSize) {
        final dy = rb.localToGlobal(Offset.zero).dy;
        if (dy >= 80 && dy <= 420) return i;
      }
    }
    return ((count - 1) * ratio).round().clamp(0, count - 1);
  }

  Future<void> _flushProgressAndDwell({
    required String reason,
    bool keepRunning = true,
  }) async {
    final article = _article;
    final userId = _cachedUserId;
    final repo = _cachedArticleRepo;
    final analytics = _cachedAnalytics;
    final prefs = _cachedPrefs;

    if (article == null || userId == null || repo == null) return;

    final now = DateTime.now();
    final validMs = _dwellMeter.flushValidDurationMs(
      now,
      keepRunning: keepRunning,
    );
    final addSec = (validMs / 1000).round();

    final scrollOffset = _scrollCtrl.hasClients
        ? _scrollCtrl.offset
        : (_progress?.scrollOffset ?? 0.0);
    final isDone = _completedNotifier.value;
    final saved = await repo.saveReadingProgress(
      userId: userId,
      articleId: article.id,
      progressPercent: isDone ? 1.0 : _progressNotifier.value,
      scrollOffset: scrollOffset,
      lastParagraphIndex: _lastParagraphIndex,
      addReadSeconds: addSec,
      markCompleted: isDone,
    );
    _progress = saved;

    if (validMs > 0 && analytics != null) {
      analytics.track(AnalyticsEventName.readDuration, {
        'article_id': article.id,
        'duration_ms': validMs,
        'max_scroll_depth': double.parse(
          _dwellMeter.maxScrollDepth.toStringAsFixed(3),
        ),
        'current_depth': double.parse(
          _dwellMeter.currentDepth.toStringAsFixed(3),
        ),
        'theme': prefs.themeMode.key,
        'font_size': prefs.fontSize.round(),
        'is_foreground': true,
        'exit_reason': reason,
      });
    }
  }

  Future<void> _completeArticle({required String trigger}) async {
    final article = _article;
    final userId = _cachedUserId;
    if (article == null || userId == null) return;

    _completedNotifier.value = true;
    _progressNotifier.value = 1.0;

    await _flushProgressAndDwell(reason: 'article_complete', keepRunning: true);

    final repo = ref.read(articleRepositoryProvider);
    final updated = await repo.saveReadingProgress(
      userId: userId,
      articleId: article.id,
      progressPercent: 1.0,
      scrollOffset: _scrollCtrl.hasClients ? _scrollCtrl.offset : 0,
      lastParagraphIndex: article.paragraphs.length - 1,
      markCompleted: true,
    );
    _progress = updated;

    final results = await Future.wait<int>([
      repo.computeReadingStreak(userId),
      ref
          .read(vocabularyRepositoryProvider)
          .countCollectedForArticle(userId: userId, articleId: article.id),
    ]);
    final streak = results[0];
    final vocabCount = results[1];

    ref.read(analyticsServiceProvider).track(AnalyticsEventName.articleFinish, {
      'article_id': article.id,
      'total_read_seconds': updated.totalReadSeconds,
      'word_collected_count': vocabCount,
      'streak_days': streak,
      'completion_trigger': trigger,
    });

    if (mounted && !_celebrationShown) {
      _celebrationShown = true;
      final palette = LexiPalette.of(
        context,
        ref.read(readerPreferencesProvider).themeMode,
      );
      await ArticleCelebrationOverlay.show(
        context,
        palette: palette,
        articleTitle: article.title,
        readSeconds: updated.totalReadSeconds,
        wordsCollected: vocabCount,
        streakDays: streak,
        hasNextArticle: _adjacent.next != null,
        onNextArticle: _adjacent.next != null
            ? () => _switchArticle(_adjacent.next!)
            : null,
      );
    }
  }

  Future<void> _switchArticle(Article target) async {
    _stopAudioPlayback(emitTelemetry: true, updateState: false);
    await _flushProgressAndDwell(reason: 'switch_adjacent', keepRunning: false);
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      InteractiveHeroPageRoute(
        useSlideTransition: true,
        builder: (_) => ReaderScreen(
          articleId: target.id,
          initialArticle: target,
          source: 'prev_next',
        ),
      ),
    );
  }

  Future<void> _onWordLongPress({
    required String rawWord,
    required int paragraphIndex,
    required String paragraphText,
  }) async {
    final article = _article;
    if (article == null) return;
    final normalized = DictionaryService.normalizeWord(rawWord);
    if (normalized.isEmpty) return;

    HapticFeedback.mediumImpact();
    _dwellMeter.onUserInteraction(DateTime.now());
    _activeWordNotifier.value = normalized;

    final dictService = ref.read(dictionaryServiceProvider);
    await dictService.ensureLoaded();
    final contextSentence = _extractSentence(paragraphText, rawWord);
    final result = dictService.lookup(
      rawWord,
      contextSentence: contextSentence,
    );
    final phraseMatch = dictService.findPhraseMatch(
      rawWord: rawWord,
      contextSentence: contextSentence,
    );

    ref.read(analyticsServiceProvider).track(AnalyticsEventName.wordLookup, {
      'article_id': article.id,
      'word': normalized,
      'paragraph_index': paragraphIndex,
      'dict_source': result.entry.source,
      'matched_lemma': result.matchedLemma,
      'is_offline_hit': true,
      if (phraseMatch != null) 'phrase_match': phraseMatch.matchedLemma,
    });

    if (!mounted) return;
    final palette = LexiPalette.of(
      context,
      ref.read(readerPreferencesProvider).themeMode,
    );
    final alreadyCollected = _collectedWords.contains(normalized);
    final phraseNormalized = phraseMatch == null
        ? null
        : DictionaryService.normalizeWord(phraseMatch.entry.word);
    final alreadyPhraseCollected =
        phraseNormalized != null && _collectedWords.contains(phraseNormalized);

    final tts = ref.read(offlineTtsServiceProvider);
    final aiService = ref.read(aiServiceProvider);

    Future<bool> toggleCollectFor(
      bool nextCollected,
      String targetWord,
      DictionaryLookupResult targetLookup,
    ) async {
      final targetNorm = DictionaryService.normalizeWord(targetWord);
      final vocabNotifier = ref.read(vocabularyProvider.notifier);
      if (nextCollected) {
        await vocabNotifier.collectWord(
          rawWord: targetWord,
          dictEntry: targetLookup.entry,
          articleId: article.id,
          articleTitle: article.title,
          paragraphIndex: paragraphIndex,
          contextSentence: contextSentence,
        );
        if (mounted) {
          setState(() => _collectedWords = {..._collectedWords, targetNorm});
        }
        return true;
      } else {
        await vocabNotifier.removeWordInArticle(
          wordNormalized: targetNorm,
          articleId: article.id,
          paragraphIndex: paragraphIndex,
        );
        if (mounted) {
          final copy = {..._collectedWords}..remove(targetNorm);
          setState(() => _collectedWords = copy);
        }
        return false;
      }
    }

    await WordLookupSheet.show(
      context,
      rawWord: rawWord,
      lookupResult: result,
      phraseMatch: phraseMatch,
      contextSentence: contextSentence,
      initiallyCollected: alreadyCollected,
      initiallyPhraseCollected: alreadyPhraseCollected,
      palette: palette,
      onSpeakWord: () => tts.speakWord(rawWord),
      onSpeakTarget: (targetWord) => tts.speakWord(targetWord),
      onSpeakSentence: () => tts.speakSentence(contextSentence),
      onRequestAiExplain: ({bool forceRefresh = false}) =>
          aiService.explainWordInContext(
            rawWord: rawWord,
            contextSentence: contextSentence,
            articleId: article.id,
            articleTitle: article.title,
            localLookup: result,
            forceRefresh: forceRefresh,
          ),
      onRequestAiExplainTarget:
          (targetWord, targetLookup, {bool forceRefresh = false}) =>
              aiService.explainWordInContext(
                rawWord: targetWord,
                contextSentence: contextSentence,
                articleId: article.id,
                articleTitle: article.title,
                localLookup: targetLookup,
                forceRefresh: forceRefresh,
              ),
      onToggleCollect: (nextCollected) =>
          toggleCollectFor(nextCollected, rawWord, result),
      onToggleCollectTarget: toggleCollectFor,
    );

    if (mounted) {
      _activeWordNotifier.value = null;
    }
  }

  String _extractSentence(String paragraph, String word) {
    final sentences = paragraph.split(RegExp(r'(?<=[.!?])\s+'));
    final lower = word.toLowerCase();
    for (final s in sentences) {
      if (s.toLowerCase().contains(lower)) return s.trim();
    }
    return paragraph;
  }

  Future<void> _jumpToParagraphIndex(int targetIdx, String bannerText) async {
    if (!_scrollCtrl.hasClients ||
        targetIdx < 0 ||
        targetIdx >= _paragraphKeys.length) {
      return;
    }
    setState(() => _dynamicHighlightParagraph = targetIdx);
    if (_paragraphKeys[targetIdx].currentContext == null &&
        _article != null &&
        _article!.paragraphs.isNotEmpty) {
      final approxRatio = (targetIdx / _article!.paragraphs.length).clamp(
        0.0,
        1.0,
      );
      final approxOffset = (_scrollCtrl.position.maxScrollExtent * approxRatio)
          .clamp(0.0, _scrollCtrl.position.maxScrollExtent);
      _scrollCtrl.jumpTo(approxOffset);
      await Future<void>.delayed(const Duration(milliseconds: 36));
    }
    final ctx = _paragraphKeys[targetIdx].currentContext;
    if (ctx != null && ctx.mounted) {
      _isRestoringPosition = true;
      await Scrollable.ensureVisible(
        ctx,
        alignment: 0.25,
        duration: const Duration(milliseconds: 480),
        curve: Curves.easeOutCubic,
      );
      _isRestoringPosition = false;
      if (mounted) {
        _jumpHighlightCtrl.forward(from: 0.0);
        _showTransientBanner(bannerText);
      }
    }
  }

  Future<void> _openAiSheet({int initialTabIndex = 0}) async {
    final article = _article;
    if (article == null) return;
    HapticFeedback.lightImpact();
    final palette = LexiPalette.of(
      context,
      ref.read(readerPreferencesProvider).themeMode,
    );
    final aiService = ref.read(aiServiceProvider);

    await ArticleAiSheet.show(
      context,
      article: article,
      palette: palette,
      initialTabIndex: initialTabIndex,
      loadEnrichment: ({bool forceRefresh = false}) =>
          aiService.enrichArticle(article: article, forceRefresh: forceRefresh),
      onQuizSubmitted:
          ({
            required int score,
            required int total,
            required int durationMs,
            required enrichment,
          }) {
            ref
                .read(analyticsServiceProvider)
                .track(AnalyticsEventName.quizSubmit, {
                  'article_id': article.id,
                  'difficulty': article.difficulty,
                  'score': score,
                  'total_questions': total,
                  'passed': score >= ((total + 1) ~/ 2),
                  'duration_ms': durationMs,
                  'source': enrichment.source.wireName,
                  'cefr_level': enrichment.cefrLevel,
                });
          },
      onJumpToParagraph: (paraIdx) {
        _jumpToParagraphIndex(paraIdx, '已定位至测验依据第 ${paraIdx + 1} 段');
      },
    );
  }

  // ── Offline Paragraph-by-Paragraph Audio Player ─────────────────────────────

  void _toggleAudioDock() {
    HapticFeedback.lightImpact();
    if (_audioDockVisible) {
      _stopAudioPlayback(emitTelemetry: true, updateState: true);
    } else {
      final startIdx = _lastParagraphIndex
          .clamp(0, math.max(0, (_article?.paragraphs.length ?? 1) - 1))
          .toInt();
      _startAudioAtParagraph(startIdx);
    }
  }

  Future<void> _startAudioAtParagraph(int idx) async {
    final article = _article;
    if (article == null || article.paragraphs.isEmpty) return;
    final clampedIdx = idx.clamp(0, article.paragraphs.length - 1);
    final paragraph = article.paragraphs[clampedIdx];

    _audioAdvanceTimer?.cancel();
    _dwellMeter.onUserInteraction(DateTime.now());
    _audioStartedAt ??= DateTime.now();
    _audioParagraphsPlayed += 1;

    setState(() {
      _audioDockVisible = true;
      _isAudioPlaying = true;
      _audioParagraphIndex = clampedIdx;
    });

    unawaited(_scrollParagraphIntoView(clampedIdx));
    unawaited(
      _cachedTts?.speakParagraph(paragraph, speedMultiplier: _audioSpeed),
    );

    // Estimate playback duration from word count & active speed so continuous
    // paragraph-by-paragraph listening advances naturally across all 3 platforms.
    final wordCount = paragraph
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .length;
    final estimatedMs = math.max(
      3200,
      ((wordCount / (2.55 * _audioSpeed)) * 1000).round() + 1200,
    );
    _audioAdvanceTimer = Timer(Duration(milliseconds: estimatedMs), () {
      if (!mounted || !_isAudioPlaying || !_audioDockVisible) return;
      if (clampedIdx + 1 < article.paragraphs.length) {
        _startAudioAtParagraph(clampedIdx + 1);
      } else {
        _stopAudioPlayback(emitTelemetry: true, updateState: true);
        if (mounted) _showTransientBanner('全篇离线听书朗读完毕');
      }
    });
  }

  void _toggleAudioPlayPause() {
    HapticFeedback.selectionClick();
    if (_isAudioPlaying) {
      _audioAdvanceTimer?.cancel();
      unawaited(_cachedTts?.stop());
      setState(() => _isAudioPlaying = false);
    } else {
      _startAudioAtParagraph(_audioParagraphIndex);
    }
  }

  void _stepAudioParagraph(int delta) {
    final article = _article;
    if (article == null || article.paragraphs.isEmpty) return;
    HapticFeedback.selectionClick();
    final next = (_audioParagraphIndex + delta).clamp(
      0,
      article.paragraphs.length - 1,
    );
    _startAudioAtParagraph(next);
  }

  void _cycleAudioSpeed() {
    HapticFeedback.selectionClick();
    final nextSpeed = _audioSpeed < 0.9
        ? 1.0
        : _audioSpeed < 1.15
        ? 1.25
        : 0.75;
    setState(() => _audioSpeed = nextSpeed);
    if (_isAudioPlaying) {
      _startAudioAtParagraph(_audioParagraphIndex);
    }
  }

  void _stopAudioPlayback({
    required bool emitTelemetry,
    required bool updateState,
  }) {
    _audioAdvanceTimer?.cancel();
    _audioAdvanceTimer = null;
    unawaited(_cachedTts?.stop());

    if (emitTelemetry &&
        _audioParagraphsPlayed > 0 &&
        _article != null &&
        _cachedAnalytics != null) {
      final durationMs = _audioStartedAt == null
          ? 0
          : DateTime.now()
                .difference(_audioStartedAt!)
                .inMilliseconds
                .clamp(500, 3600000);
      unawaited(
        _cachedAnalytics!.track(AnalyticsEventName.ttsListen, {
          'article_id': _article!.id,
          'paragraphs_played': _audioParagraphsPlayed,
          'speed_rate': _audioSpeed,
          'duration_ms': durationMs,
        }),
      );
    }
    _audioStartedAt = null;
    _audioParagraphsPlayed = 0;

    if (updateState && mounted) {
      setState(() {
        _audioDockVisible = false;
        _isAudioPlaying = false;
      });
    } else {
      _audioDockVisible = false;
      _isAudioPlaying = false;
    }
  }

  Future<void> _scrollParagraphIntoView(int idx) async {
    if (!_scrollCtrl.hasClients || idx < 0 || idx >= _paragraphKeys.length) {
      return;
    }
    final ctx = _paragraphKeys[idx].currentContext;
    if (ctx != null && ctx.mounted) {
      _isRestoringPosition = true;
      await Scrollable.ensureVisible(
        ctx,
        alignment: 0.28,
        duration: const Duration(milliseconds: 360),
        curve: Curves.easeOutCubic,
      );
      _isRestoringPosition = false;
    }
  }

  // ── Inline Paragraph Bilingual Translation ────────────────────────────────

  Future<void> _toggleParagraphTranslation(
    int index, {
    bool forceRefresh = false,
  }) async {
    final article = _article;
    if (article == null || index < 0 || index >= article.paragraphs.length) {
      return;
    }
    HapticFeedback.selectionClick();
    _dwellMeter.onUserInteraction(DateTime.now());

    if (!forceRefresh && _expandedTranslations.contains(index)) {
      setState(() => _expandedTranslations.remove(index));
      return;
    }

    setState(() {
      _expandedTranslations.add(index);
    });

    if (!forceRefresh && _paragraphTranslations.containsKey(index)) {
      return;
    }

    setState(() => _loadingTranslations.add(index));
    try {
      final dictService = ref.read(dictionaryServiceProvider);
      await dictService.ensureLoaded();
      final aiService = ref.read(aiServiceProvider);
      final translated = await aiService.translateParagraph(
        article: article,
        paragraphIndex: index,
        dictionary: dictService,
        forceRefresh: forceRefresh,
      );
      if (mounted) {
        setState(() {
          _paragraphTranslations[index] = translated;
          _loadingTranslations.remove(index);
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _loadingTranslations.remove(index));
      }
    }
  }

  Future<void> _toggleBilingualAll() async {
    final article = _article;
    if (article == null || article.paragraphs.isEmpty) return;
    HapticFeedback.lightImpact();

    if (_bilingualAllMode) {
      setState(() {
        _bilingualAllMode = false;
        _expandedTranslations.clear();
      });
      return;
    }

    setState(() {
      _bilingualAllMode = true;
      for (int i = 0; i < article.paragraphs.length; i++) {
        _expandedTranslations.add(i);
      }
    });

    final dictService = ref.read(dictionaryServiceProvider);
    await dictService.ensureLoaded();
    final aiService = ref.read(aiServiceProvider);
    for (int i = 0; i < article.paragraphs.length; i++) {
      if (!mounted || !_bilingualAllMode) return;
      if (_paragraphTranslations.containsKey(i)) continue;
      setState(() => _loadingTranslations.add(i));
      final translated = await aiService.translateParagraph(
        article: article,
        paragraphIndex: i,
        dictionary: dictService,
      );
      if (mounted) {
        setState(() {
          _paragraphTranslations[i] = translated;
          _loadingTranslations.remove(i);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final prefs = ref.watch(readerPreferencesProvider);
    _cachedPrefs = prefs;
    final palette = LexiPalette.of(context, prefs.themeMode);
    final article = _article;

    return HeroMode(
      enabled: widget.source == 'list',
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
        color: palette.background,
        child: Scaffold(
          backgroundColor: Colors.transparent,
          body: article == null
              ? Center(child: CircularProgressIndicator(color: palette.accent))
              : Listener(
                  onPointerDown: (_) =>
                      _dwellMeter.onUserInteraction(DateTime.now()),
                  child: Stack(
                    children: [
                      CustomScrollView(
                        key: const Key('reader_scroll_view'),
                        controller: _scrollCtrl,
                        physics: const BouncingScrollPhysics(),
                        slivers: [
                          // Collapsible cover header with Hero #1a
                          SliverAppBar(
                            expandedHeight: 248,
                            pinned: true,
                            stretch: true,
                            backgroundColor: palette.background,
                            foregroundColor: palette.inkPrimary,
                            leading: Padding(
                              padding: const EdgeInsets.all(8),
                              child: _circleIconButton(
                                key: const Key('reader_back_btn'),
                                icon: Icons.arrow_back_ios_new_rounded,
                                onTap: () => Navigator.of(context).pop(),
                              ),
                            ),
                            actions: [
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 9,
                                ),
                                child: _circleIconButton(
                                  key: const Key('reader_audio_btn'),
                                  icon: _audioDockVisible
                                      ? Icons.graphic_eq_rounded
                                      : Icons.headphones_rounded,
                                  active: _audioDockVisible,
                                  activeColor: palette.accent,
                                  onTap: _toggleAudioDock,
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.fromLTRB(5, 9, 0, 9),
                                child: _circleIconButton(
                                  key: const Key('reader_ai_btn'),
                                  icon: Icons.auto_awesome_rounded,
                                  onTap: () => _openAiSheet(initialTabIndex: 0),
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.fromLTRB(5, 9, 0, 9),
                                child: _circleIconButton(
                                  key: const Key('reader_typography_btn'),
                                  icon: Icons.text_fields_rounded,
                                  onTap: () =>
                                      ReaderSettingsSheet.show(context),
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.fromLTRB(5, 9, 12, 9),
                                child: _circleIconButton(
                                  key: const Key('reader_share_btn'),
                                  icon: Icons.ios_share_rounded,
                                  onTap: () {
                                    ShareExcerptSheet.show(
                                      context,
                                      article: article,
                                      palette: palette,
                                      onShared: (channel, len) {
                                        ref
                                            .read(analyticsServiceProvider)
                                            .track(
                                              AnalyticsEventName.articleShare,
                                              {
                                                'article_id': article.id,
                                                'share_channel': channel,
                                                'quote_length': len,
                                              },
                                            );
                                      },
                                    );
                                  },
                                ),
                              ),
                            ],
                            flexibleSpace: FlexibleSpaceBar(
                              background: Hero(
                                tag: 'article-cover-${article.id}',
                                flightShuttleBuilder: articleCoverHeroShuttle,
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    Image.asset(
                                      article.coverAsset,
                                      fit: BoxFit.cover,
                                      cacheWidth: 960,
                                    ),
                                    DecoratedBox(
                                      decoration: BoxDecoration(
                                        gradient: LinearGradient(
                                          begin: Alignment.topCenter,
                                          end: Alignment.bottomCenter,
                                          colors: [
                                            Colors.black.withValues(
                                              alpha: 0.25,
                                            ),
                                            Colors.transparent,
                                            palette.background.withValues(
                                              alpha: 0.92,
                                            ),
                                          ],
                                          stops: const [0.0, 0.55, 1.0],
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),

                          // Article header & metadata
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(22, 6, 22, 0),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      _pill(
                                        CategoryMeta.byKey(
                                          article.category,
                                        ).label,
                                        CategoryMeta.byKey(
                                          article.category,
                                        ).color,
                                      ),
                                      const SizedBox(width: 8),
                                      _pill(
                                        DifficultyMeta.byCode(
                                          article.difficulty,
                                        ).label,
                                        DifficultyMeta.byCode(
                                          article.difficulty,
                                        ).color,
                                      ),
                                      const Spacer(),
                                      Text(
                                        '${article.estimatedMinutes} min · ${article.wordCount} words',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                          color: palette.inkMuted,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 14),
                                  Hero(
                                    tag: 'article-title-${article.id}',
                                    flightShuttleBuilder:
                                        articleTitleHeroShuttle,
                                    child: Material(
                                      type: MaterialType.transparency,
                                      child: Text(
                                        article.title,
                                        style: TextStyle(
                                          fontSize: 27,
                                          fontWeight: FontWeight.w800,
                                          height: 1.22,
                                          letterSpacing: -0.6,
                                          color: palette.inkPrimary,
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  FadeTransition(
                                    opacity: _contentFade,
                                    child: SlideTransition(
                                      position: _contentSlide,
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            article.subtitle,
                                            style: TextStyle(
                                              fontSize: 15.5,
                                              height: 1.48,
                                              fontStyle: FontStyle.italic,
                                              color: palette.inkSecondary,
                                            ),
                                          ),
                                          const SizedBox(height: 14),
                                          Row(
                                            children: [
                                              CircleAvatar(
                                                radius: 13,
                                                backgroundColor:
                                                    palette.accentSoft,
                                                child: Text(
                                                  article.author.isNotEmpty
                                                      ? article.author[0]
                                                      : 'L',
                                                  style: TextStyle(
                                                    fontSize: 12,
                                                    fontWeight: FontWeight.w800,
                                                    color: palette.accent,
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                              Text(
                                                article.author,
                                                style: TextStyle(
                                                  fontSize: 13,
                                                  fontWeight: FontWeight.w700,
                                                  color: palette.inkPrimary,
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                              Text(
                                                '·  ${article.publishedAt.substring(0, 10)}',
                                                style: TextStyle(
                                                  fontSize: 12.5,
                                                  color: palette.inkMuted,
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 14),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 12,
                                              vertical: 8,
                                            ),
                                            decoration: BoxDecoration(
                                              color: palette.surfaceElevated,
                                              borderRadius:
                                                  BorderRadius.circular(11),
                                            ),
                                            child: Row(
                                              children: [
                                                Icon(
                                                  Icons.touch_app_rounded,
                                                  size: 16,
                                                  color: palette.accent,
                                                ),
                                                const SizedBox(width: 8),
                                                Expanded(
                                                  child: Text(
                                                    '长按单词查词/识别短语 · 点「译」展开段内双语',
                                                    style: TextStyle(
                                                      fontSize: 12,
                                                      color:
                                                          palette.inkSecondary,
                                                    ),
                                                  ),
                                                ),
                                                const SizedBox(width: 8),
                                                GestureDetector(
                                                  key: const Key(
                                                    'reader_bilingual_all_btn',
                                                  ),
                                                  onTap: _toggleBilingualAll,
                                                  child: Container(
                                                    padding:
                                                        const EdgeInsets.symmetric(
                                                          horizontal: 9,
                                                          vertical: 4,
                                                        ),
                                                    decoration: BoxDecoration(
                                                      color: _bilingualAllMode
                                                          ? palette.accent
                                                          : palette.surface,
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                            8,
                                                          ),
                                                      border: Border.all(
                                                        color: _bilingualAllMode
                                                            ? palette.accent
                                                            : palette.border,
                                                      ),
                                                    ),
                                                    child: Text(
                                                      _bilingualAllMode
                                                          ? '收起双语'
                                                          : '全文双语',
                                                      style: TextStyle(
                                                        fontSize: 11,
                                                        fontWeight:
                                                            FontWeight.w700,
                                                        color: _bilingualAllMode
                                                            ? Colors.white
                                                            : palette.accent,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                          const SizedBox(height: 22),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),

                          // Lazy-built pre-tokenized paragraphs (0 rebuilds on scroll!)
                          SliverPadding(
                            padding: const EdgeInsets.symmetric(horizontal: 22),
                            sliver: SliverList.builder(
                              itemCount: _tokenizedParagraphs.length,
                              itemBuilder: (context, index) {
                                final paragraphText = article.paragraphs[index];
                                final tokens = _tokenizedParagraphs[index];
                                final activeHighlightPara =
                                    _dynamicHighlightParagraph ??
                                    widget.highlightParagraphIndex;
                                final isJumpTarget =
                                    activeHighlightPara == index;
                                final key = index < _paragraphKeys.length
                                    ? _paragraphKeys[index]
                                    : null;

                                return FadeTransition(
                                  opacity: _contentFade,
                                  child: SlideTransition(
                                    position: _contentSlide,
                                    child: RepaintBoundary(
                                      child: ValueListenableBuilder<String?>(
                                        valueListenable: _activeWordNotifier,
                                        builder: (context, activeWord, _) {
                                          return _InteractiveParagraphItem(
                                            key: key,
                                            tokens: tokens,
                                            paragraphIndex: index,
                                            paragraphText: paragraphText,
                                            collectedWords: _collectedWords,
                                            activeLongPressWord: activeWord,
                                            highlightWord: isJumpTarget
                                                ? widget.highlightWord
                                                : null,
                                            isJumpTarget: isJumpTarget,
                                            isAudioActive:
                                                _audioDockVisible &&
                                                _audioParagraphIndex == index,
                                            isTranslationExpanded:
                                                _expandedTranslations.contains(
                                                  index,
                                                ),
                                            isTranslationLoading:
                                                _loadingTranslations.contains(
                                                  index,
                                                ),
                                            translation:
                                                _paragraphTranslations[index],
                                            jumpHighlightCtrl:
                                                _jumpHighlightCtrl,
                                            palette: palette,
                                            prefs: prefs,
                                            onWordLongPress: _onWordLongPress,
                                            onToggleTranslation: () =>
                                                _toggleParagraphTranslation(
                                                  index,
                                                ),
                                            onRefreshTranslation: () =>
                                                _toggleParagraphTranslation(
                                                  index,
                                                  forceRefresh: true,
                                                ),
                                            onListenParagraph: () =>
                                                _startAudioAtParagraph(index),
                                          );
                                        },
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),

                          // Footer: Finish CTA + Previous / Next article cards
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(
                                22,
                                16,
                                22,
                                130,
                              ),
                              child: Column(
                                children: [
                                  ValueListenableBuilder<bool>(
                                    valueListenable: _completedNotifier,
                                    builder: (context, isCompleted, _) {
                                      return SizedBox(
                                        width: double.infinity,
                                        child: FilledButton.icon(
                                          key: const Key('reader_finish_btn'),
                                          onPressed: () {
                                            _celebrationShown = false;
                                            _completeArticle(
                                              trigger: 'manual_button',
                                            );
                                          },
                                          icon: Icon(
                                            isCompleted
                                                ? Icons.verified_rounded
                                                : Icons
                                                      .check_circle_outline_rounded,
                                          ),
                                          label: Text(
                                            isCompleted
                                                ? '已完成精读（再次查看庆祝）'
                                                : '标记本篇已读完并打卡',
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w700,
                                              fontSize: 15,
                                            ),
                                          ),
                                          style: FilledButton.styleFrom(
                                            backgroundColor: isCompleted
                                                ? palette.success
                                                : palette.accent,
                                            padding: const EdgeInsets.symmetric(
                                              vertical: 14,
                                            ),
                                            shape: RoundedRectangleBorder(
                                              borderRadius:
                                                  BorderRadius.circular(14),
                                            ),
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                  const SizedBox(height: 10),
                                  SizedBox(
                                    width: double.infinity,
                                    child: OutlinedButton.icon(
                                      key: const Key('reader_quiz_btn'),
                                      onPressed: () =>
                                          _openAiSheet(initialTabIndex: 1),
                                      icon: Icon(
                                        Icons.auto_awesome_rounded,
                                        size: 18,
                                        color: palette.accent,
                                      ),
                                      label: Text(
                                        'GLM 摘要分级 & 3 题精读理解测验',
                                        style: TextStyle(
                                          fontWeight: FontWeight.w700,
                                          fontSize: 14,
                                          color: palette.accent,
                                        ),
                                      ),
                                      style: OutlinedButton.styleFrom(
                                        side: BorderSide(
                                          color: palette.accent.withValues(
                                            alpha: 0.45,
                                          ),
                                        ),
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 13,
                                        ),
                                        shape: RoundedRectangleBorder(
                                          borderRadius: BorderRadius.circular(
                                            14,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 22),
                                  Divider(color: palette.border),
                                  const SizedBox(height: 16),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: _adjacentCard(
                                          key: const Key(
                                            'reader_prev_article_btn',
                                          ),
                                          direction: '上一篇',
                                          article: _adjacent.previous,
                                          palette: palette,
                                          alignRight: false,
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: _adjacentCard(
                                          key: const Key(
                                            'reader_next_article_btn',
                                          ),
                                          direction: '下一篇',
                                          article: _adjacent.next,
                                          palette: palette,
                                          alignRight: true,
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),

                      // Floating restored-position / jump-back toast pill
                      Positioned(
                        top: MediaQuery.paddingOf(context).top + 58,
                        left: 24,
                        right: 24,
                        child: IgnorePointer(
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 260),
                            child: _restoredBannerText == null
                                ? const SizedBox.shrink()
                                : Center(
                                    child: Container(
                                      key: ValueKey(_restoredBannerText),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 14,
                                        vertical: 8,
                                      ),
                                      decoration: BoxDecoration(
                                        color: palette.inkPrimary.withValues(
                                          alpha: 0.9,
                                        ),
                                        borderRadius: BorderRadius.circular(20),
                                        boxShadow: [
                                          BoxShadow(
                                            color: Colors.black.withValues(
                                              alpha: 0.16,
                                            ),
                                            blurRadius: 12,
                                          ),
                                        ],
                                      ),
                                      child: Text(
                                        _restoredBannerText!,
                                        style: TextStyle(
                                          color: palette.background,
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ),
                          ),
                        ),
                      ),

                      // Isolated Bottom Progress Bar / Floating Offline Audio Dock
                      Positioned(
                        left: 16,
                        right: 16,
                        bottom: MediaQuery.paddingOf(context).bottom + 12,
                        child: RepaintBoundary(
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 220),
                            child: _audioDockVisible
                                ? _AudioPlayerDock(
                                    key: const ValueKey('audio_dock'),
                                    isPlaying: _isAudioPlaying,
                                    paragraphIndex: _audioParagraphIndex,
                                    totalParagraphs: article.paragraphs.length,
                                    speed: _audioSpeed,
                                    palette: palette,
                                    onPlayPause: _toggleAudioPlayPause,
                                    onPrev: () => _stepAudioParagraph(-1),
                                    onNext: () => _stepAudioParagraph(1),
                                    onCycleSpeed: _cycleAudioSpeed,
                                    onClose: () => _stopAudioPlayback(
                                      emitTelemetry: true,
                                      updateState: true,
                                    ),
                                  )
                                : ValueListenableBuilder<double>(
                                    key: const ValueKey('progress_dock'),
                                    valueListenable: _progressNotifier,
                                    builder: (context, progress, _) {
                                      return ValueListenableBuilder<bool>(
                                        valueListenable: _completedNotifier,
                                        builder: (context, isCompleted, _) {
                                          return _BottomProgressBar(
                                            progress: progress,
                                            isCompleted: isCompleted,
                                            collectedCount:
                                                _collectedWords.length,
                                            palette: palette,
                                            onOpenSettings: () =>
                                                ReaderSettingsSheet.show(
                                                  context,
                                                ),
                                          );
                                        },
                                      );
                                    },
                                  ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
        ),
      ),
    );
  }

  Widget _adjacentCard({
    Key? key,
    required String direction,
    required Article? article,
    required LexiPalette palette,
    required bool alignRight,
  }) {
    if (article == null) {
      return Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: palette.surfaceElevated.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: palette.border),
        ),
        child: Text(
          '$direction：已到尽头',
          textAlign: alignRight ? TextAlign.right : TextAlign.left,
          style: TextStyle(fontSize: 12, color: palette.inkMuted),
        ),
      );
    }
    return GestureDetector(
      key: key,
      onTap: () => _switchArticle(article),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: palette.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: palette.border),
        ),
        child: Column(
          crossAxisAlignment: alignRight
              ? CrossAxisAlignment.end
              : CrossAxisAlignment.start,
          children: [
            Text(
              alignRight ? '$direction →' : '← $direction',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: palette.accent,
              ),
            ),
            const SizedBox(height: 5),
            Text(
              article.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: alignRight ? TextAlign.right : TextAlign.left,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                height: 1.3,
                color: palette.inkPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _circleIconButton({
    Key? key,
    required IconData icon,
    required VoidCallback onTap,
    bool active = false,
    Color? activeColor,
  }) {
    return GestureDetector(
      key: key,
      onTap: onTap,
      child: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: active
              ? (activeColor ?? const Color(0xFFC2410C))
              : Colors.black.withValues(alpha: 0.42),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, color: Colors.white, size: 17),
      ),
    );
  }

  Widget _pill(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }
}

/// Memoized interactive paragraph widget:
/// - Keeps its `LongPressGestureRecognizer` list alive across unrelated parent rebuilds
/// - Only regenerates `InlineSpan` styles when `collectedWords`, `activeLongPressWord`,
///   `prefs`, or `palette` changes.
class _InteractiveParagraphItem extends StatefulWidget {
  const _InteractiveParagraphItem({
    super.key,
    required this.tokens,
    required this.paragraphIndex,
    required this.paragraphText,
    required this.collectedWords,
    required this.activeLongPressWord,
    required this.highlightWord,
    required this.isJumpTarget,
    required this.isAudioActive,
    required this.isTranslationExpanded,
    required this.isTranslationLoading,
    required this.translation,
    required this.jumpHighlightCtrl,
    required this.palette,
    required this.prefs,
    required this.onWordLongPress,
    required this.onToggleTranslation,
    required this.onRefreshTranslation,
    required this.onListenParagraph,
  });

  final List<_ParagraphToken> tokens;
  final int paragraphIndex;
  final String paragraphText;
  final Set<String> collectedWords;
  final String? activeLongPressWord;
  final String? highlightWord;
  final bool isJumpTarget;
  final bool isAudioActive;
  final bool isTranslationExpanded;
  final bool isTranslationLoading;
  final AiParagraphTranslation? translation;
  final AnimationController jumpHighlightCtrl;
  final LexiPalette palette;
  final ReaderPreferences prefs;
  final Future<void> Function({
    required String rawWord,
    required int paragraphIndex,
    required String paragraphText,
  })
  onWordLongPress;
  final VoidCallback onToggleTranslation;
  final VoidCallback onRefreshTranslation;
  final VoidCallback onListenParagraph;

  @override
  State<_InteractiveParagraphItem> createState() =>
      _InteractiveParagraphItemState();
}

class _InteractiveParagraphItemState extends State<_InteractiveParagraphItem> {
  final List<LongPressGestureRecognizer> _recognizers = [];
  List<InlineSpan> _cachedSpans = const [];

  @override
  void initState() {
    super.initState();
    _initRecognizers();
    _rebuildSpans();
  }

  @override
  void didUpdateWidget(covariant _InteractiveParagraphItem old) {
    super.didUpdateWidget(old);
    if (!identical(old.tokens, widget.tokens)) {
      _disposeRecognizers();
      _initRecognizers();
      _rebuildSpans();
      return;
    }
    if (!identical(old.collectedWords, widget.collectedWords) ||
        old.activeLongPressWord != widget.activeLongPressWord ||
        old.highlightWord != widget.highlightWord ||
        old.isJumpTarget != widget.isJumpTarget ||
        old.palette != widget.palette ||
        old.prefs.fontSize != widget.prefs.fontSize ||
        old.prefs.lineHeight != widget.prefs.lineHeight) {
      _rebuildSpans();
    }
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  void _initRecognizers() {
    for (final token in widget.tokens) {
      if (!token.isWord) continue;
      final rec =
          LongPressGestureRecognizer(
              duration: const Duration(milliseconds: 340),
            )
            ..onLongPress = () => widget.onWordLongPress(
              rawWord: token.text,
              paragraphIndex: widget.paragraphIndex,
              paragraphText: widget.paragraphText,
            );
      _recognizers.add(rec);
    }
  }

  void _disposeRecognizers() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  void _rebuildSpans() {
    final spans = <InlineSpan>[];
    final targetWordLower = widget.highlightWord?.toLowerCase();
    final palette = widget.palette;
    int recIdx = 0;

    for (final token in widget.tokens) {
      if (!token.isWord) {
        spans.add(TextSpan(text: token.text));
        continue;
      }
      final normalized = token.normalizedWord!;
      final isCollected = widget.collectedWords.contains(normalized);
      final isActive = widget.activeLongPressWord == normalized;
      final isJumpWord =
          widget.isJumpTarget &&
          targetWordLower != null &&
          normalized == targetWordLower;

      spans.add(
        TextSpan(
          text: token.text,
          recognizer: _recognizers[recIdx++],
          style: isActive || isJumpWord || isCollected
              ? TextStyle(
                  backgroundColor: isActive || isJumpWord
                      ? palette.highlightBg
                      : palette.accentSoft.withValues(alpha: 0.72),
                  decoration: TextDecoration.underline,
                  decorationStyle: TextDecorationStyle.dotted,
                  decorationColor: isJumpWord
                      ? palette.highlightBorder
                      : palette.accent,
                  decorationThickness: 1.8,
                  fontWeight: isJumpWord ? FontWeight.w700 : null,
                )
              : null,
        ),
      );
    }
    _cachedSpans = spans;
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final textRich = Text.rich(
      TextSpan(
        style: TextStyle(
          fontSize: widget.prefs.fontSize,
          height: widget.prefs.lineHeight,
          color: p.inkPrimary,
          letterSpacing: 0.1,
        ),
        children: _cachedSpans,
      ),
    );

    final paraHeader = Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: Row(
        children: [
          Text(
            'P${widget.paragraphIndex + 1}',
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              color: widget.isAudioActive ? p.accent : p.inkMuted,
              fontFamily: 'Courier',
            ),
          ),
          if (widget.isAudioActive) ...[
            const SizedBox(width: 6),
            Icon(Icons.graphic_eq_rounded, size: 13, color: p.accent),
            const SizedBox(width: 3),
            Text(
              '朗读中',
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                color: p.accent,
              ),
            ),
          ],
          const Spacer(),
          GestureDetector(
            key: Key('para_listen_btn_${widget.paragraphIndex}'),
            onTap: widget.onListenParagraph,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: Icon(
                Icons.volume_up_outlined,
                size: 15,
                color: widget.isAudioActive ? p.accent : p.inkMuted,
              ),
            ),
          ),
          const SizedBox(width: 2),
          GestureDetector(
            key: Key('para_translate_btn_${widget.paragraphIndex}'),
            onTap: widget.onToggleTranslation,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: widget.isTranslationExpanded
                    ? p.accent
                    : p.surfaceElevated,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: widget.isTranslationExpanded ? p.accent : p.border,
                ),
              ),
              child: Text(
                '译',
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w800,
                  color: widget.isTranslationExpanded
                      ? Colors.white
                      : p.inkSecondary,
                ),
              ),
            ),
          ),
        ],
      ),
    );

    final translationBox = AnimatedSize(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: !widget.isTranslationExpanded
          ? const SizedBox.shrink()
          : Container(
              key: Key('para_translation_box_${widget.paragraphIndex}'),
              width: double.infinity,
              margin: const EdgeInsets.only(top: 10),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: p.surfaceElevated.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(12),
                border: Border(left: BorderSide(color: p.accent, width: 3)),
              ),
              child: widget.isTranslationLoading && widget.translation == null
                  ? Row(
                      children: [
                        SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: p.accent,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '正在加载段落中文译文…',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: p.inkSecondary,
                          ),
                        ),
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              widget.translation?.fromCache == true
                                  ? '双语译文 · SQLite 缓存'
                                  : '双语译文 · ${widget.translation?.source.label ?? '离线双语'}',
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                                color: p.accent,
                              ),
                            ),
                            const Spacer(),
                            GestureDetector(
                              onTap: widget.onRefreshTranslation,
                              child: Icon(
                                Icons.refresh_rounded,
                                size: 14,
                                color: p.inkMuted,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 5),
                        Text(
                          widget.translation?.translationZh ?? '',
                          style: TextStyle(
                            fontSize: 13.5,
                            height: 1.55,
                            color: p.inkSecondary,
                          ),
                        ),
                      ],
                    ),
            ),
    );

    final bodyColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [paraHeader, textRich, translationBox],
    );

    if (!widget.isJumpTarget) {
      return AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        margin: const EdgeInsets.only(bottom: 18),
        padding: widget.isAudioActive
            ? const EdgeInsets.fromLTRB(12, 10, 12, 12)
            : EdgeInsets.zero,
        decoration: widget.isAudioActive
            ? BoxDecoration(
                color: p.accentSoft.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(14),
                border: Border(left: BorderSide(color: p.accent, width: 3.5)),
              )
            : const BoxDecoration(),
        child: bodyColumn,
      );
    }

    return AnimatedBuilder(
      animation: widget.jumpHighlightCtrl,
      builder: (context, child) {
        final ctrl = widget.jumpHighlightCtrl;
        final wave = ctrl.isAnimating
            ? (0.5 - 0.5 * (1 - ctrl.value) * (1 - ctrl.value))
            : 0.0;
        final pulse = ctrl.isAnimating
            ? ((1 - ctrl.value) *
                  (0.5 +
                      0.5 *
                          ((ctrl.value * 4 * 3.14159).abs() % 2 < 1
                              ? 1.0
                              : 0.3)))
            : 0.12;
        return Container(
          margin: const EdgeInsets.only(bottom: 18),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: p.highlightBg.withValues(
              alpha: (pulse + wave * 0.15).clamp(0.15, 0.72),
            ),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: p.highlightBorder.withValues(alpha: 0.65),
              width: 1.4,
            ),
          ),
          child: child,
        );
      },
      child: bodyColumn,
    );
  }
}

class _AudioPlayerDock extends StatelessWidget {
  const _AudioPlayerDock({
    super.key,
    required this.isPlaying,
    required this.paragraphIndex,
    required this.totalParagraphs,
    required this.speed,
    required this.palette,
    required this.onPlayPause,
    required this.onPrev,
    required this.onNext,
    required this.onCycleSpeed,
    required this.onClose,
  });

  final bool isPlaying;
  final int paragraphIndex;
  final int totalParagraphs;
  final double speed;
  final LexiPalette palette;
  final VoidCallback onPlayPause;
  final VoidCallback onPrev;
  final VoidCallback onNext;
  final VoidCallback onCycleSpeed;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final speedLabel = speed == 0.75
        ? '0.75×'
        : speed == 1.25
        ? '1.25×'
        : '1.0×';

    return Container(
      key: const Key('reader_audio_dock'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: palette.surface.withValues(alpha: 0.96),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: palette.accent.withValues(alpha: 0.4)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.14),
            blurRadius: 20,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Row(
        children: [
          IconButton(
            key: const Key('audio_prev_btn'),
            visualDensity: VisualDensity.compact,
            onPressed: paragraphIndex > 0 ? onPrev : null,
            icon: Icon(
              Icons.skip_previous_rounded,
              color: paragraphIndex > 0 ? palette.inkPrimary : palette.inkMuted,
            ),
          ),
          GestureDetector(
            key: const Key('audio_play_pause_btn'),
            onTap: onPlayPause,
            child: Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: palette.accent,
                shape: BoxShape.circle,
              ),
              child: Icon(
                isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                color: Colors.white,
                size: 21,
              ),
            ),
          ),
          IconButton(
            key: const Key('audio_next_btn'),
            visualDensity: VisualDensity.compact,
            onPressed: paragraphIndex + 1 < totalParagraphs ? onNext : null,
            icon: Icon(
              Icons.skip_next_rounded,
              color: paragraphIndex + 1 < totalParagraphs
                  ? palette.inkPrimary
                  : palette.inkMuted,
            ),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '离线听书 · 第 ${paragraphIndex + 1}/$totalParagraphs 段',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    color: palette.inkPrimary,
                  ),
                ),
                Text(
                  isPlaying ? '自动连读下一段' : '已暂停',
                  style: TextStyle(fontSize: 10.5, color: palette.inkMuted),
                ),
              ],
            ),
          ),
          GestureDetector(
            key: const Key('audio_speed_btn'),
            onTap: onCycleSpeed,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              decoration: BoxDecoration(
                color: palette.accentSoft,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                speedLabel,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                  color: palette.accent,
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            key: const Key('audio_close_btn'),
            visualDensity: VisualDensity.compact,
            onPressed: onClose,
            icon: Icon(Icons.close_rounded, size: 19, color: palette.inkMuted),
          ),
        ],
      ),
    );
  }
}

class _BottomProgressBar extends StatelessWidget {
  const _BottomProgressBar({
    required this.progress,
    required this.isCompleted,
    required this.collectedCount,
    required this.palette,
    required this.onOpenSettings,
  });

  final double progress;
  final bool isCompleted;
  final int collectedCount;
  final LexiPalette palette;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final target = isCompleted ? 1.0 : progress.clamp(0.0, 1.0);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: palette.surface.withValues(alpha: 0.94),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: palette.border),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.10),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(end: target),
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        builder: (context, value, _) {
          return Row(
            children: [
              SizedBox(
                width: 42,
                child: Text(
                  '${(value * 100).round()}%',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: isCompleted ? palette.success : palette.accent,
                  ),
                ),
              ),
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: value,
                    minHeight: 6,
                    backgroundColor: palette.surfaceElevated,
                    valueColor: AlwaysStoppedAnimation<Color>(
                      isCompleted ? palette.success : palette.accent,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Row(
                children: [
                  Icon(Icons.bookmark_rounded, size: 15, color: palette.accent),
                  const SizedBox(width: 3),
                  Text(
                    '$collectedCount',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: palette.inkSecondary,
                    ),
                  ),
                ],
              ),
              const SizedBox(width: 10),
              GestureDetector(
                onTap: onOpenSettings,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: palette.surfaceElevated,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'Aa',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                      color: palette.inkPrimary,
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
