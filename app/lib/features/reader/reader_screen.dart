import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/analytics/analytics_rules.dart';
import '../../core/analytics/analytics_schema.dart';
import '../../core/analytics/analytics_service.dart';
import '../../core/db/models.dart';
import '../../core/widgets/celebration_overlay.dart';
import '../../core/widgets/interactive_hero_route.dart';
import '../articles/article_repository.dart';
import '../vocabulary/dictionary_service.dart';
import '../vocabulary/word_lookup_sheet.dart';
import 'reader_settings_sheet.dart';
import 'share_excerpt_sheet.dart';

/// Immersive editorial English article reader:
/// - Shared-element Hero cover + headline (paired with [InteractiveHeroPageRoute])
/// - First-screen content fade + slide entrance (#2)
/// - Adjustable font size, line height, and Light / Sepia / Dark themes
/// - Long-press any English word for offline dictionary lookup & collection
/// - Exact reading position persistence & crash-safe lifecycle flush
/// - Jump-back paragraph auto-scroll & amber pulse highlight from Vocabulary
/// - Smooth bottom progress bar + Canvas celebration on completion (#3)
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
  final List<GestureRecognizer> _wordRecognizers = [];

  Article? _article;
  ReadingProgress? _progress;
  AdjacentArticles _adjacent = const AdjacentArticles();
  Set<String> _collectedWords = {};

  // Cached references so dispose() can flush SQLite safely without touching disposed `ref`
  String? _cachedUserId;
  ArticleRepository? _cachedArticleRepo;
  AnalyticsService? _cachedAnalytics;
  ReaderPreferences _cachedPrefs = const ReaderPreferences();

  double _liveProgress = 0.0;
  int _lastParagraphIndex = 0;
  bool _isCompleted = false;
  bool _celebrationShown = false;
  bool _isRestoringPosition = false;
  String? _restoredBannerText;
  String? _activeLongPressWord;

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
    _cachedUserId = ref.read(authProvider).user?.id;
    _cachedArticleRepo = ref.read(articleRepositoryProvider);
    _cachedAnalytics = ref.read(analyticsServiceProvider);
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
    _flushProgressAndDwell(reason: 'exit_reader', keepRunning: false);
    _disposeRecognizers();
    _scrollCtrl.removeListener(_handleScroll);
    _scrollCtrl.dispose();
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
      // Immediately flush both SQLite progress and valid reading duration before OS kills app
      _flushProgressAndDwell(reason: 'app_backgrounded', keepRunning: false);
      _dwellMeter.pause(now);
    } else if (state == AppLifecycleState.resumed) {
      _dwellMeter.resume(now);
    }
  }

  void _disposeRecognizers() {
    for (final r in _wordRecognizers) {
      r.dispose();
    }
    _wordRecognizers.clear();
  }

  Future<void> _bootstrapReader() async {
    final userId = ref.read(authProvider).user?.id;
    if (userId == null) return;

    await ref.read(dictionaryServiceProvider).ensureLoaded();

    final repo = ref.read(articleRepositoryProvider);
    final vocabRepo = ref.read(vocabularyRepositoryProvider);
    final analytics = ref.read(analyticsServiceProvider);
    final net = ref.read(networkProvider);

    final sw = Stopwatch()..start();
    final fetched = await repo.fetchArticleById(
      articleId: widget.articleId,
      userId: userId,
    );
    sw.stop();

    if (!mounted || fetched == null) return;

    final adj = await repo.fetchAdjacentArticles(widget.articleId);
    final savedWords = await vocabRepo.fetchCollectedWordsForArticle(
      userId: userId,
      articleId: widget.articleId,
    );

    if (!mounted) return;

    _paragraphKeys
      ..clear()
      ..addAll(
        List.generate(fetched.article.paragraphs.length, (_) => GlobalKey()),
      );

    final savedProg = fetched.progress;
    setState(() {
      _article = fetched.article;
      _progress = savedProg;
      _adjacent = adj;
      _collectedWords = savedWords;
      _liveProgress = savedProg?.progressPercent ?? 0.0;
      _lastParagraphIndex = savedProg?.lastParagraphIndex ?? 0;
      _isCompleted = savedProg?.isCompleted ?? false;
      _celebrationShown = _isCompleted;
    });

    _dwellMeter.start(
      DateTime.now(),
      initialDepth: savedProg?.progressPercent ?? 0.0,
    );

    // Emit article_open + offline_cache_hit telemetry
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

    // Play content first-screen entrance smoothly once Hero is landing
    Future<void>.delayed(const Duration(milliseconds: 90), () {
      if (mounted) _contentIntroCtrl.forward();
    });

    // Restore exact position or jump to vocabulary highlight paragraph after layout
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Future<void>.delayed(const Duration(milliseconds: 160), () {
        if (!mounted) return;
        _restoreOrJumpPosition();
      });
    });
  }

  Future<void> _restoreOrJumpPosition() async {
    if (!_scrollCtrl.hasClients) return;

    // Case 1: Jump back from Vocabulary to exact source paragraph + pulse highlight
    final targetIdx = widget.highlightParagraphIndex;
    if (targetIdx != null &&
        targetIdx >= 0 &&
        targetIdx < _paragraphKeys.length) {
      final ctx = _paragraphKeys[targetIdx].currentContext;
      if (ctx != null) {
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

    // Case 2: Exact progress restoration from SQLite on reopen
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
    final approxParagraph = _estimateCurrentParagraph(ratio);

    _dwellMeter.onScroll(DateTime.now(), ratio);

    if ((ratio - _liveProgress).abs() >= 0.008 ||
        approxParagraph != _lastParagraphIndex) {
      setState(() {
        _liveProgress = _isCompleted ? 1.0 : ratio;
        _lastParagraphIndex = approxParagraph;
      });
    }

    // Auto-complete celebration once reader reaches >= 95% depth
    if (!_isCompleted && ratio >= 0.95) {
      _completeArticle(trigger: 'scroll_bottom');
    }

    _scrollSaveDebounce?.cancel();
    _scrollSaveDebounce = Timer(const Duration(milliseconds: 350), () {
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
    final saved = await repo.saveReadingProgress(
      userId: userId,
      articleId: article.id,
      progressPercent: _isCompleted ? 1.0 : _liveProgress,
      scrollOffset: scrollOffset,
      lastParagraphIndex: _lastParagraphIndex,
      addReadSeconds: addSec,
      markCompleted: _isCompleted,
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
    final userId = ref.read(authProvider).user?.id;
    if (article == null || userId == null) return;

    setState(() {
      _isCompleted = true;
      _liveProgress = 1.0;
    });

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

    final streak = await repo.computeReadingStreak(userId);
    final vocabCount = await ref
        .read(vocabularyRepositoryProvider)
        .countCollectedForArticle(userId: userId, articleId: article.id);

    ref.read(analyticsServiceProvider).track(AnalyticsEventName.articleFinish, {
      'article_id': article.id,
      'total_read_seconds': updated.totalReadSeconds,
      'word_collected_count': vocabCount,
      'streak_days': streak,
      'completion_trigger': trigger,
    });

    if (mounted && !_celebrationShown) {
      _celebrationShown = true;
      final palette = LexiPalette.ofMode(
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
    await _flushProgressAndDwell(reason: 'switch_adjacent', keepRunning: false);
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      InteractiveHeroPageRoute(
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
    setState(() => _activeLongPressWord = normalized);

    final dictService = ref.read(dictionaryServiceProvider);
    await dictService.ensureLoaded();
    final contextSentence = _extractSentence(paragraphText, rawWord);
    final result = dictService.lookup(
      rawWord,
      contextSentence: contextSentence,
    );

    ref.read(analyticsServiceProvider).track(AnalyticsEventName.wordLookup, {
      'article_id': article.id,
      'word': normalized,
      'paragraph_index': paragraphIndex,
      'dict_source': result.entry.source,
      'matched_lemma': result.matchedLemma,
      'is_offline_hit': true,
    });

    if (!mounted) return;
    final palette = LexiPalette.ofMode(
      ref.read(readerPreferencesProvider).themeMode,
    );
    final alreadyCollected = _collectedWords.contains(normalized);

    await WordLookupSheet.show(
      context,
      rawWord: rawWord,
      lookupResult: result,
      contextSentence: contextSentence,
      initiallyCollected: alreadyCollected,
      palette: palette,
      onToggleCollect: (nextCollected) async {
        final vocabNotifier = ref.read(vocabularyProvider.notifier);
        if (nextCollected) {
          await vocabNotifier.collectWord(
            rawWord: rawWord,
            dictEntry: result.entry,
            articleId: article.id,
            articleTitle: article.title,
            paragraphIndex: paragraphIndex,
            contextSentence: contextSentence,
          );
          if (mounted) {
            setState(() => _collectedWords = {..._collectedWords, normalized});
          }
          return true;
        } else {
          await vocabNotifier.removeWordInArticle(
            wordNormalized: normalized,
            articleId: article.id,
            paragraphIndex: paragraphIndex,
          );
          if (mounted) {
            final copy = {..._collectedWords}..remove(normalized);
            setState(() => _collectedWords = copy);
          }
          return false;
        }
      },
    );

    if (mounted) {
      setState(() => _activeLongPressWord = null);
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

  List<InlineSpan> _buildInteractiveSpans({
    required String paragraph,
    required int paragraphIndex,
    required LexiPalette palette,
    required ReaderPreferences prefs,
    required bool isJumpTarget,
  }) {
    final spans = <InlineSpan>[];
    final tokenRegex = RegExp(r"([A-Za-z][A-Za-z'-]*)|([^A-Za-z]+)");
    final targetWordLower = widget.highlightWord?.toLowerCase();

    for (final match in tokenRegex.allMatches(paragraph)) {
      final wordToken = match.group(1);
      final nonWordToken = match.group(2);
      if (nonWordToken != null) {
        spans.add(TextSpan(text: nonWordToken));
        continue;
      }
      if (wordToken == null) continue;

      final normalized = DictionaryService.normalizeWord(wordToken);
      final isCollected = _collectedWords.contains(normalized);
      final isActive = _activeLongPressWord == normalized;
      final isJumpWord =
          isJumpTarget &&
          targetWordLower != null &&
          normalized == targetWordLower;

      final recognizer =
          LongPressGestureRecognizer(
              duration: const Duration(milliseconds: 340),
            )
            ..onLongPress = () => _onWordLongPress(
              rawWord: wordToken,
              paragraphIndex: paragraphIndex,
              paragraphText: paragraph,
            );
      _wordRecognizers.add(recognizer);

      spans.add(
        TextSpan(
          text: wordToken,
          recognizer: recognizer,
          style: TextStyle(
            backgroundColor: isActive || isJumpWord
                ? palette.highlightBg
                : isCollected
                ? palette.accentSoft.withValues(alpha: 0.72)
                : null,
            decoration: isCollected || isJumpWord
                ? TextDecoration.underline
                : null,
            decorationStyle: TextDecorationStyle.dotted,
            decorationColor: isJumpWord
                ? palette.highlightBorder
                : palette.accent,
            decorationThickness: 1.8,
            fontWeight: isJumpWord ? FontWeight.w700 : null,
          ),
        ),
      );
    }
    return spans;
  }

  @override
  Widget build(BuildContext context) {
    final prefs = ref.watch(readerPreferencesProvider);
    _cachedPrefs = prefs;
    final palette = LexiPalette.ofMode(prefs.themeMode);
    final article = _article;

    // Dispose prior recognizers before rebuilding word spans
    _disposeRecognizers();

    return AnimatedContainer(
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
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: _circleIconButton(
                                key: const Key('reader_typography_btn'),
                                icon: Icons.text_fields_rounded,
                                onTap: () => ReaderSettingsSheet.show(context),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(6, 8, 12, 8),
                              child: _circleIconButton(
                                key: const Key('reader_share_btn'),
                                icon: Icons.ios_share_rounded,
                                onTap: () {
                                  ShareExcerptSheet.show(
                                    context,
                                    article: article,
                                    palette: palette,
                                    onShared: (channel, len) {
                                      ref.read(analyticsServiceProvider).track(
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
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  Image.asset(
                                    article.coverAsset,
                                    fit: BoxFit.cover,
                                  ),
                                  DecoratedBox(
                                    decoration: BoxDecoration(
                                      gradient: LinearGradient(
                                        begin: Alignment.topCenter,
                                        end: Alignment.bottomCenter,
                                        colors: [
                                          Colors.black.withValues(alpha: 0.25),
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

                        // Article header + body
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(22, 6, 22, 130),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                // Category / Difficulty / Meta tags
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

                                // Shared Element #1b: Headline Hero
                                Hero(
                                  tag: 'article-title-${article.id}',
                                  flightShuttleBuilder: articleTitleHeroShuttle,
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

                                // First-screen fade + slide body entrance (#2)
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

                                        // Subtle interactive hint pill
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 12,
                                            vertical: 8,
                                          ),
                                          decoration: BoxDecoration(
                                            color: palette.surfaceElevated,
                                            borderRadius: BorderRadius.circular(
                                              11,
                                            ),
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
                                                  '长按任意英文单词即可取词释义并收藏 · 右滑随时跟手返回',
                                                  style: TextStyle(
                                                    fontSize: 12,
                                                    color: palette.inkSecondary,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(height: 22),

                                        // Paragraphs with long-press word tokenization & jump-back pulse
                                        for (
                                          int i = 0;
                                          i < article.paragraphs.length;
                                          i++
                                        )
                                          _buildParagraph(
                                            index: i,
                                            text: article.paragraphs[i],
                                            palette: palette,
                                            prefs: prefs,
                                          ),

                                        const SizedBox(height: 16),

                                        // Manual finish button (also auto-triggers at >=95%)
                                        SizedBox(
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
                                              _isCompleted
                                                  ? Icons.verified_rounded
                                                  : Icons
                                                        .check_circle_outline_rounded,
                                            ),
                                            label: Text(
                                              _isCompleted
                                                  ? '已完成精读（再次查看庆祝）'
                                                  : '标记本篇已读完并打卡',
                                              style: const TextStyle(
                                                fontWeight: FontWeight.w700,
                                                fontSize: 15,
                                              ),
                                            ),
                                            style: FilledButton.styleFrom(
                                              backgroundColor: _isCompleted
                                                  ? palette.success
                                                  : palette.accent,
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    vertical: 14,
                                                  ),
                                              shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(14),
                                              ),
                                            ),
                                          ),
                                        ),

                                        const SizedBox(height: 26),
                                        Divider(color: palette.border),
                                        const SizedBox(height: 16),

                                        // Previous / Next article switcher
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

                    // Floating Bottom Progress Capsule (#3 Smooth progress advancement)
                    Positioned(
                      left: 16,
                      right: 16,
                      bottom: MediaQuery.paddingOf(context).bottom + 12,
                      child: _BottomProgressBar(
                        progress: _liveProgress,
                        isCompleted: _isCompleted,
                        collectedCount: _collectedWords.length,
                        palette: palette,
                        onOpenSettings: () => ReaderSettingsSheet.show(context),
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }

  Widget _buildParagraph({
    required int index,
    required String text,
    required LexiPalette palette,
    required ReaderPreferences prefs,
  }) {
    final isJumpTarget = widget.highlightParagraphIndex == index;
    final key = index < _paragraphKeys.length ? _paragraphKeys[index] : null;
    final spans = _buildInteractiveSpans(
      paragraph: text,
      paragraphIndex: index,
      palette: palette,
      prefs: prefs,
      isJumpTarget: isJumpTarget,
    );

    final content = Text.rich(
      TextSpan(
        style: TextStyle(
          fontSize: prefs.fontSize,
          height: prefs.lineHeight,
          color: palette.inkPrimary,
          letterSpacing: 0.1,
        ),
        children: spans,
      ),
    );

    if (!isJumpTarget) {
      return Padding(
        key: key,
        padding: const EdgeInsets.only(bottom: 20),
        child: content,
      );
    }

    return AnimatedBuilder(
      key: key,
      animation: _jumpHighlightCtrl,
      builder: (context, child) {
        // Two smooth amber glow pulses upon jumping back from Vocabulary
        final wave = _jumpHighlightCtrl.isAnimating
            ? (0.5 -
                  0.5 *
                      (1 - _jumpHighlightCtrl.value) *
                      (1 - _jumpHighlightCtrl.value))
            : 0.0;
        final pulse = _jumpHighlightCtrl.isAnimating
            ? ((1 - _jumpHighlightCtrl.value) *
                  (0.5 +
                      0.5 *
                          ((_jumpHighlightCtrl.value * 4 * 3.14159).abs() % 2 <
                                  1
                              ? 1.0
                              : 0.3)))
            : 0.12;
        return Container(
          margin: const EdgeInsets.only(bottom: 20),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: palette.highlightBg.withValues(
              alpha: (pulse + wave * 0.15).clamp(0.15, 0.72),
            ),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: palette.highlightBorder.withValues(alpha: 0.65),
              width: 1.4,
            ),
          ),
          child: child,
        );
      },
      child: content,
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
  }) {
    return GestureDetector(
      key: key,
      onTap: onTap,
      child: Container(
        width: 38,
        height: 38,
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.42),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, color: Colors.white, size: 18),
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
