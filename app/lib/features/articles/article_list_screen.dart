import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/analytics/analytics_rules.dart';
import '../../core/analytics/analytics_schema.dart';
import '../../core/db/models.dart';
import '../../core/widgets/elastic_tab_bar.dart';
import '../../core/widgets/interactive_hero_route.dart';
import '../../core/widgets/progress_widgets.dart';
import '../../core/widgets/shimmer_skeleton.dart';
import '../debug/debug_panel_screen.dart';
import '../reader/reader_screen.dart';
import 'article_import_screen.dart';
import 'article_search_screen.dart';

class ArticleListScreen extends ConsumerStatefulWidget {
  const ArticleListScreen({super.key, this.isTabActive = true});

  final bool isTabActive;

  @override
  ConsumerState<ArticleListScreen> createState() => _ArticleListScreenState();
}

class _ArticleListScreenState extends ConsumerState<ArticleListScreen> {
  final _scrollCtrl = ScrollController();
  final _impressionEvaluator = ImpressionEvaluator();
  final Map<String, GlobalKey> _cardKeys = {};
  final Set<String> _animatedKeys = {};
  Timer? _exposureCheckTimer;
  DateTime _lastScrollExposureCheck = DateTime.fromMillisecondsSinceEpoch(0);
  int _lastFilterEpoch = -1;

  @override
  void initState() {
    super.initState();
    _scrollCtrl.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref
          .read(articleListProvider.notifier)
          .loadInitial(showBriefSkeleton: false);
      _scheduleExposureProbe();
    });
    _syncExposureTimer();
  }

  @override
  void didUpdateWidget(covariant ArticleListScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isTabActive != widget.isTabActive) {
      _syncExposureTimer();
    }
  }

  void _syncExposureTimer() {
    if (widget.isTabActive) {
      _exposureCheckTimer ??= Timer.periodic(
        const Duration(milliseconds: 250),
        (_) => _evaluateVisibleCards(),
      );
      _scheduleExposureProbe();
    } else {
      _exposureCheckTimer?.cancel();
      _exposureCheckTimer = null;
    }
  }

  @override
  void dispose() {
    _exposureCheckTimer?.cancel();
    _scrollCtrl.removeListener(_onScroll);
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollCtrl.hasClients) return;
    final pos = _scrollCtrl.position;
    if (pos.pixels >= pos.maxScrollExtent - 280) {
      ref.read(articleListProvider.notifier).loadMore();
    }
    final now = DateTime.now();
    if (now.difference(_lastScrollExposureCheck).inMilliseconds >= 120) {
      _lastScrollExposureCheck = now;
      _evaluateVisibleCards();
    }
  }

  void _scheduleExposureProbe() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _evaluateVisibleCards();
    });
  }

  void _evaluateVisibleCards() {
    if (!mounted || !widget.isTabActive) return;
    final listState = ref.read(articleListProvider);
    if (listState.isInitialLoading || listState.items.isEmpty) return;

    final viewportHeight = MediaQuery.sizeOf(context).height;
    final now = DateTime.now();
    final analytics = ref.read(analyticsServiceProvider);

    for (int i = 0; i < listState.items.length; i++) {
      final item = listState.items[i];
      if (_impressionEvaluator.isAlreadyExposed(
        listState.listSessionId,
        item.article.id,
      )) {
        continue;
      }
      final key = _cardKeys[item.article.id];
      final cardCtx = key?.currentContext;
      if (cardCtx == null) continue;
      final renderObj = cardCtx.findRenderObject();
      if (renderObj is! RenderBox || !renderObj.hasSize) continue;

      final topLeft = renderObj.localToGlobal(Offset.zero);
      final height = renderObj.size.height;
      if (height <= 0) continue;

      final visibleTop = topLeft.dy.clamp(0.0, viewportHeight);
      final visibleBottom = (topLeft.dy + height).clamp(0.0, viewportHeight);
      final visibleHeight = (visibleBottom - visibleTop).clamp(0.0, height);
      final ratio = visibleHeight / height;

      final impression = _impressionEvaluator.updateVisibility(
        listSessionId: listState.listSessionId,
        articleId: item.article.id,
        visibleRatio: ratio,
        now: now,
      );

      if (impression != null) {
        analytics.track(AnalyticsEventName.articleListExpose, {
          'article_id': item.article.id,
          'category': item.article.category,
          'difficulty': item.article.difficulty,
          'position': i,
          'visible_ratio': impression.visibleRatio,
          'dwell_ms': impression.dwellMs,
          'list_session_id': listState.listSessionId,
        });
      }
    }
  }

  Future<void> _openArticle(ArticleWithProgress item) async {
    HapticFeedback.lightImpact();
    await Navigator.of(context).push(
      InteractiveHeroPageRoute(
        builder: (_) => ReaderScreen(
          articleId: item.article.id,
          initialArticle: item.article,
          source: 'list',
        ),
      ),
    );
    if (mounted) {
      await ref
          .read(articleListProvider.notifier)
          .refreshSingleArticle(item.article.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final listState = ref.watch(articleListProvider);
    final prefs = ref.watch(readerPreferencesProvider);
    final net = ref.watch(networkProvider);
    final auth = ref.watch(authProvider);
    final palette = LexiPalette.of(context, prefs.themeMode);

    if (listState.filterEpoch != _lastFilterEpoch) {
      _lastFilterEpoch = listState.filterEpoch;
      _animatedKeys.clear();
      _scheduleExposureProbe();
    }

    return Scaffold(
      backgroundColor: palette.background,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            // Editorial top header
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 12, 14, 10),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            Text(
                              'LexiRead',
                              style: TextStyle(
                                fontSize: 25,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.7,
                                color: palette.inkPrimary,
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: net.isOffline
                                    ? palette.warning.withValues(alpha: 0.16)
                                    : palette.success.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    net.isOffline
                                        ? Icons.airplanemode_active_rounded
                                        : Icons.offline_pin_rounded,
                                    size: 12,
                                    color: net.isOffline
                                        ? palette.warning
                                        : palette.success,
                                  ),
                                  const SizedBox(width: 3),
                                  Text(
                                    net.isOffline ? '离线模式' : '本地就绪',
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w700,
                                      color: net.isOffline
                                          ? palette.warning
                                          : palette.success,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Hi, ${auth.user?.displayName ?? 'Reader'} · 每日精选双语精读',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: palette.inkMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  // Paste-to-Import Custom Article (GLM Summary + Hybrid CEFR + Quiz)
                  IconButton(
                    key: const Key('open_import_btn'),
                    tooltip: '导入英文文章（GLM 分级与出题）',
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                    onPressed: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const ArticleImportScreen(),
                        ),
                      );
                    },
                    icon: Container(
                      padding: const EdgeInsets.all(7.5),
                      decoration: BoxDecoration(
                        color: palette.accentSoft,
                        borderRadius: BorderRadius.circular(11),
                        border: Border.all(
                          color: palette.accent.withValues(alpha: 0.3),
                        ),
                      ),
                      child: Icon(
                        Icons.add_rounded,
                        size: 18,
                        color: palette.accent,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  // FTS5 Full-Text Search button
                  IconButton(
                    key: const Key('open_search_btn'),
                    tooltip: '全文搜索（SQLite FTS5）',
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                    onPressed: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const ArticleSearchScreen(),
                        ),
                      );
                    },
                    icon: Container(
                      padding: const EdgeInsets.all(7.5),
                      decoration: BoxDecoration(
                        color: palette.surface,
                        borderRadius: BorderRadius.circular(11),
                        border: Border.all(color: palette.border),
                      ),
                      child: Icon(
                        Icons.search_rounded,
                        size: 18,
                        color: palette.inkPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  // Quick Debug / Offline Simulation button
                  IconButton(
                    key: const Key('open_debug_panel_btn'),
                    tooltip: '埋点与离线调试面板',
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                    onPressed: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const DebugPanelScreen(),
                        ),
                      );
                    },
                    icon: Container(
                      padding: const EdgeInsets.all(7.5),
                      decoration: BoxDecoration(
                        color: palette.surface,
                        borderRadius: BorderRadius.circular(11),
                        border: Border.all(color: palette.border),
                      ),
                      child: Icon(
                        Icons.tune_rounded,
                        size: 18,
                        color: palette.inkPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // Animated Offline Banner when in airplane mode
            AnimatedSize(
              duration: const Duration(milliseconds: 240),
              curve: Curves.easeOutCubic,
              child: net.isOffline
                  ? Container(
                      margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: palette.warning.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: palette.warning.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.airplanemode_active_rounded,
                            size: 16,
                            color: palette.warning,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '飞行模式运行中 · 文章阅读、长按取词与进度写入均在本地 SQLite 闭环',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: palette.inkPrimary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    )
                  : const SizedBox.shrink(),
            ),

            // Category Elastic Tab Bar (#4 micro-interaction)
            ElasticCategoryBar(
              categories: CategoryMeta.items,
              selectedKey: listState.category,
              palette: palette,
              onSelected: (cat) =>
                  ref.read(articleListProvider.notifier).selectCategory(cat),
            ),
            const SizedBox(height: 10),

            // Difficulty filter chips
            SizedBox(
              height: 34,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: DifficultyMeta.items.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (context, index) {
                  final diff = DifficultyMeta.items[index];
                  final selected = listState.difficulty == diff.code;
                  return GestureDetector(
                    key: Key('diff_chip_${diff.code}'),
                    onTap: () {
                      HapticFeedback.selectionClick();
                      ref
                          .read(articleListProvider.notifier)
                          .selectDifficulty(diff.code);
                    },
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 220),
                      curve: Curves.easeOutCubic,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: selected ? diff.color : palette.surface,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: selected ? diff.color : palette.border,
                        ),
                      ),
                      child: Center(
                        child: Text(
                          diff.label,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: selected
                                ? Colors.white
                                : palette.inkSecondary,
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 8),

            // Main article feed (Skeleton -> Staggered ListView.builder)
            Expanded(
              child: listState.isInitialLoading
                  ? ArticleListSkeleton(palette: palette)
                  : listState.items.isEmpty
                  ? _EmptyFilterState(
                      palette: palette,
                      onReset: () {
                        ref
                            .read(articleListProvider.notifier)
                            .selectCategory('all');
                        ref
                            .read(articleListProvider.notifier)
                            .selectDifficulty('all');
                      },
                    )
                  : RefreshIndicator(
                      color: palette.accent,
                      backgroundColor: palette.surface,
                      onRefresh: () async {
                        final res = await ref
                            .read(articleListProvider.notifier)
                            .refresh();
                        if (context.mounted && res.message != null) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(res.message!),
                              duration: const Duration(seconds: 2),
                            ),
                          );
                        }
                      },
                      child: ListView.builder(
                        key: const Key('article_list_view'),
                        controller: _scrollCtrl,
                        physics: const AlwaysScrollableScrollPhysics(
                          parent: BouncingScrollPhysics(),
                        ),
                        padding: const EdgeInsets.fromLTRB(16, 6, 16, 28),
                        itemCount: listState.items.length + 1,
                        itemBuilder: (context, index) {
                          if (index == listState.items.length) {
                            if (listState.isLoadingMore) {
                              return Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 20,
                                ),
                                child: Center(
                                  child: SizedBox(
                                    width: 22,
                                    height: 22,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2.2,
                                      color: palette.accent,
                                    ),
                                  ),
                                ),
                              );
                            }
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 20),
                              child: Center(
                                child: Text(
                                  listState.hasMore
                                      ? '上拉加载更多文章'
                                      : '已展示全部 ${listState.items.length} 篇本地精选文章',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: palette.inkMuted,
                                  ),
                                ),
                              ),
                            );
                          }

                          final item = listState.items[index];
                          final cardKey = _cardKeys.putIfAbsent(
                            item.article.id,
                            () => GlobalKey(),
                          );
                          final animId =
                              '${listState.filterEpoch}_${item.article.id}';
                          final shouldStagger =
                              index < 7 && !_animatedKeys.contains(animId);
                          if (shouldStagger) {
                            _animatedKeys.add(animId);
                          }

                          return RepaintBoundary(
                            child: _StaggerEntranceCard(
                              key: ValueKey(animId),
                              index: index,
                              animate: shouldStagger,
                              child: Padding(
                                padding: const EdgeInsets.only(bottom: 16),
                                child: _ArticleFeedCard(
                                  key: cardKey,
                                  item: item,
                                  palette: palette,
                                  onTap: () => _openArticle(item),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Content entrance animation (#2): Stagger fade + subtle upward slide for initial viewport cards.
class _StaggerEntranceCard extends StatefulWidget {
  const _StaggerEntranceCard({
    super.key,
    required this.index,
    required this.animate,
    required this.child,
  });

  final int index;
  final bool animate;
  final Widget child;

  @override
  State<_StaggerEntranceCard> createState() => _StaggerEntranceCardState();
}

class _StaggerEntranceCardState extends State<_StaggerEntranceCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _fade;
  late final Animation<Offset> _slide;
  late final bool _animateOnMount;
  Timer? _delayTimer;

  @override
  void initState() {
    super.initState();
    _animateOnMount = widget.animate;
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 380),
      value: _animateOnMount ? 0.0 : 1.0,
    );
    _fade = CurvedAnimation(parent: _ctrl, curve: Curves.easeOutCubic);
    _slide = Tween<Offset>(
      begin: const Offset(0, 0.08),
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: _ctrl, curve: Curves.easeOutQuart));

    if (_animateOnMount) {
      final delayMs = (widget.index * 45).clamp(0, 270);
      _delayTimer = Timer(Duration(milliseconds: delayMs), () {
        if (mounted) _ctrl.forward();
      });
    }
  }

  @override
  void dispose() {
    _delayTimer?.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Keep a stable widget tree topology across rebuilds so updating a single
    // card's reading progress never unmounts AnimatedProgressRing or Hero.
    if (!_animateOnMount) return widget.child;
    return FadeTransition(
      opacity: _fade,
      child: SlideTransition(position: _slide, child: widget.child),
    );
  }
}

class _ArticleFeedCard extends StatelessWidget {
  const _ArticleFeedCard({
    super.key,
    required this.item,
    required this.palette,
    required this.onTap,
  });

  final ArticleWithProgress item;
  final LexiPalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final article = item.article;
    final catMeta = CategoryMeta.byKey(article.category);
    final diffMeta = DifficultyMeta.byCode(article.difficulty);

    return GestureDetector(
      key: Key('article_card_${article.id}'),
      onTap: onTap,
      child: Container(
        decoration: BoxDecoration(
          color: palette.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: palette.border),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(
                alpha: palette.brightness == Brightness.dark ? 0.2 : 0.045,
              ),
              blurRadius: 16,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Shared Element #1a: Cover image with Hero transition
            Stack(
              children: [
                AspectRatio(
                  aspectRatio: 16 / 8.6,
                  child: Hero(
                    tag: 'article-cover-${article.id}',
                    flightShuttleBuilder: articleCoverHeroShuttle,
                    child: Image.asset(
                      article.coverAsset,
                      fit: BoxFit.cover,
                      cacheWidth: 720,
                    ),
                  ),
                ),
                // Category & Difficulty floating badges
                Positioned(
                  left: 12,
                  top: 12,
                  child: Row(
                    children: [
                      _badge(catMeta.label, catMeta.color),
                      const SizedBox(width: 6),
                      _badge(diffMeta.code, diffMeta.color),
                    ],
                  ),
                ),
                // Reading duration badge
                Positioned(
                  right: 12,
                  bottom: 10,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.56),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.schedule_rounded,
                          size: 12,
                          color: Colors.white,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          '${article.estimatedMinutes} min · ${article.wordCount} words',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),

            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 15),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Shared Element #1b: Headline Hero
                      Expanded(
                        child: Hero(
                          tag: 'article-title-${article.id}',
                          flightShuttleBuilder: articleTitleHeroShuttle,
                          child: Material(
                            type: MaterialType.transparency,
                            child: Text(
                              article.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w800,
                                height: 1.26,
                                letterSpacing: -0.35,
                                color: palette.inkPrimary,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      // Smooth animated reading progress ring (#3)
                      AnimatedProgressRing(
                        progress: item.progressPercent,
                        isCompleted: item.isCompleted,
                        activeColor: palette.accent,
                        trackColor: palette.border,
                        completedColor: palette.success,
                        size: 32,
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    article.summary,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      height: 1.48,
                      color: palette.inkSecondary,
                    ),
                  ),
                  const SizedBox(height: 11),
                  Row(
                    children: [
                      Text(
                        article.author,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: palette.inkMuted,
                        ),
                      ),
                      const Spacer(),
                      if (item.isCompleted)
                        Text(
                          '已读完',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: palette.success,
                          ),
                        )
                      else if (item.progressPercent > 0.02)
                        Text(
                          '继续阅读 · ${(item.progressPercent * 100).round()}%',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: palette.accent,
                          ),
                        )
                      else
                        Text(
                          '离线精读',
                          style: TextStyle(
                            fontSize: 12,
                            color: palette.inkMuted,
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _badge(String text, Color bg) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: bg.withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        text,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.3,
        ),
      ),
    );
  }
}

class _EmptyFilterState extends StatelessWidget {
  const _EmptyFilterState({required this.palette, required this.onReset});

  final LexiPalette palette;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.menu_book_outlined, size: 46, color: palette.inkMuted),
            const SizedBox(height: 12),
            Text(
              '当前筛选条件下暂无文章',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: palette.inkPrimary,
              ),
            ),
            const SizedBox(height: 14),
            OutlinedButton(onPressed: onReset, child: const Text('重置筛选')),
          ],
        ),
      ),
    );
  }
}
