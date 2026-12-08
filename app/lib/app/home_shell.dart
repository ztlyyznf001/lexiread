import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/analytics/analytics_schema.dart';
import '../core/widgets/elastic_tab_bar.dart';
import '../core/widgets/interactive_hero_route.dart';
import '../features/articles/article_list_screen.dart';
import '../features/insights/insights_screen.dart';
import '../features/vocabulary/vocabulary_screen.dart';
import 'providers.dart';
import 'theme.dart';

class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key});

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell>
    with WidgetsBindingObserver {
  int _tabIndex = 0;

  static const _pageNames = ['article_list', 'vocabulary_book', 'insights'];

  static const _navItems = [
    BottomNavItemData(
      icon: Icons.auto_stories_outlined,
      activeIcon: Icons.auto_stories_rounded,
      label: '精读',
      keyName: 'read',
    ),
    BottomNavItemData(
      icon: Icons.bookmark_border_rounded,
      activeIcon: Icons.bookmark_rounded,
      label: '生词本',
      keyName: 'vocab',
    ),
    BottomNavItemData(
      icon: Icons.insights_outlined,
      activeIcon: Icons.insights_rounded,
      label: '洞察',
      keyName: 'insights',
    ),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(vocabularyProvider.notifier).load();
      ref.read(analyticsServiceProvider).track(AnalyticsEventName.pageView, {
        'page_name': _pageNames[0],
        'tab_index': 0,
      });
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final analytics = ref.read(analyticsServiceProvider);
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      analytics.onAppBackgrounded();
    } else if (state == AppLifecycleState.resumed) {
      analytics.onAppForegrounded();
    }
  }

  void _switchTab(int next) {
    if (next == _tabIndex) return;
    final prevName = _pageNames[_tabIndex];
    setState(() => _tabIndex = next);
    ref.read(analyticsServiceProvider).track(AnalyticsEventName.pageView, {
      'page_name': _pageNames[next],
      'referrer_page': prevName,
      'tab_index': next,
    });
    if (next == 1) {
      ref.read(vocabularyProvider.notifier).load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final prefs = ref.watch(readerPreferencesProvider);
    final vocabCount = ref.watch(vocabularyProvider).items.length;
    final palette = LexiPalette.of(context, prefs.themeMode);

    return RouteParallaxUnderlay(
      child: Scaffold(
        backgroundColor: palette.background,
        body: IndexedStack(
          index: _tabIndex,
          children: [
            // Disable offstage Heroes when Tab 0 is inactive so pushing/popping
            // ReaderScreen from Vocabulary or Insights never flies an invisible
            // ArticleList card cover across another tab.
            HeroMode(
              enabled: _tabIndex == 0,
              child: ArticleListScreen(isTabActive: _tabIndex == 0),
            ),
            const VocabularyScreen(),
            // Rebuild Insights cleanly when selected so latest reading stats appear immediately
            if (_tabIndex == 2)
              InsightsScreen(key: ValueKey('insights_$_tabIndex'))
            else
              const SizedBox.shrink(),
          ],
        ),
        bottomNavigationBar: ElasticBottomNavBar(
          items: _navItems,
          currentIndex: _tabIndex,
          palette: palette,
          badgeCount: vocabCount,
          onTap: _switchTab,
        ),
      ),
    );
  }
}
