import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/widgets/interactive_hero_route.dart';
import '../debug/debug_panel_screen.dart';
import '../reader/reader_settings_sheet.dart';
import '../vocabulary/vocab_flashcard_screen.dart';
import 'insights_repository.dart';

/// Data Insights Dashboard Tab:
/// - Reading KPIs (Streak, Cumulative minutes, Finished articles, Vocabulary count)
/// - Animated 7-day reading duration bar chart (CustomPainter)
/// - Expose -> Open -> Finish conversion funnel powered directly by SQLite analytics_events
/// - Category distribution & Offline hit rate + Account / Debug Panel quick access
class InsightsScreen extends ConsumerStatefulWidget {
  const InsightsScreen({super.key});

  @override
  ConsumerState<InsightsScreen> createState() => _InsightsScreenState();
}

class _InsightsScreenState extends ConsumerState<InsightsScreen> {
  InsightsSnapshot? _snapshot;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final userId = ref.read(authProvider).user?.id;
    if (userId == null) return;
    final snap = await ref
        .read(insightsRepositoryProvider)
        .loadSnapshot(userId);
    if (mounted) {
      setState(() {
        _snapshot = snap;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final prefs = ref.watch(readerPreferencesProvider);
    final auth = ref.watch(authProvider);
    final palette = LexiPalette.of(context, prefs.themeMode);
    final analytics = ref.watch(analyticsServiceProvider);
    final snap = _snapshot ?? const InsightsSnapshot();

    return Scaffold(
      backgroundColor: palette.background,
      body: SafeArea(
        bottom: false,
        child: RefreshIndicator(
          color: palette.accent,
          onRefresh: _reload,
          child: ListView(
            key: const Key('insights_scroll_view'),
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 36),
            physics: const AlwaysScrollableScrollPhysics(
              parent: BouncingScrollPhysics(),
            ),
            children: [
              // Header
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '阅读洞察',
                          style: TextStyle(
                            fontSize: 25,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.6,
                            color: palette.inkPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '实时基于本地 SQLite 埋点与进度聚合计算',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: palette.inkMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  FilledButton.tonalIcon(
                    key: const Key('insights_debug_btn'),
                    onPressed: () async {
                      await Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const DebugPanelScreen(),
                        ),
                      );
                      _reload();
                    },
                    icon: const Icon(Icons.bug_report_outlined, size: 17),
                    label: const Text('埋点面板'),
                    style: FilledButton.styleFrom(
                      backgroundColor: palette.accentSoft,
                      foregroundColor: palette.accent,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              if (_loading)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 48),
                  child: Center(
                    child: CircularProgressIndicator(color: palette.accent),
                  ),
                )
              else ...[
                // 2x2 KPI Cards
                Row(
                  children: [
                    Expanded(
                      child: _kpiCard(
                        title: '连续阅读打卡',
                        value: '${snap.streakDays}',
                        unit: '天',
                        icon: Icons.local_fire_department_rounded,
                        color: palette.accent,
                        palette: palette,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _kpiCard(
                        title: '累计有效精读',
                        value:
                            '${math.max(1, (snap.totalReadSeconds / 60).round())}',
                        unit: '分钟',
                        icon: Icons.schedule_rounded,
                        color: const Color(0xFF2563EB),
                        palette: palette,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _kpiCard(
                        title: '已完成文章',
                        value: '${snap.completedArticles}',
                        unit: '篇',
                        icon: Icons.verified_rounded,
                        color: palette.success,
                        palette: palette,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _kpiCard(
                        title: '离线缓存命中',
                        value: '${(snap.offlineHitRate * 100).round()}',
                        unit: '%',
                        icon: Icons.offline_bolt_rounded,
                        color: const Color(0xFFD97706),
                        palette: palette,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),

                // 7-day Reading Duration Bar Chart
                _sectionCard(
                  palette: palette,
                  title: '近 7 日阅读时长分布（分钟）',
                  subtitle: '按前台有效停留 ≥3s 口径统计',
                  child: SizedBox(
                    height: 170,
                    child: _SevenDayBarChart(
                      points: snap.last7Days,
                      palette: palette,
                    ),
                  ),
                ),
                const SizedBox(height: 16),

                // Conversion Funnel Card
                _sectionCard(
                  palette: palette,
                  title: '文章阅读转化漏斗',
                  subtitle: '数据源：analytics_events（面积≥50%×500ms 有效曝光）',
                  child: Column(
                    children: [
                      _funnelRow(
                        label: '1. 列表有效曝光 (article_list_expose)',
                        count: snap.funnel.exposedArticles,
                        ratio: 1.0,
                        rateLabel: '100%',
                        color: const Color(0xFF2563EB),
                        palette: palette,
                      ),
                      const SizedBox(height: 12),
                      _funnelRow(
                        label: '2. 文章点击打开 (article_open)',
                        count: snap.funnel.openedArticles,
                        ratio: snap.funnel.openRate,
                        rateLabel:
                            'CTR ${(snap.funnel.openRate * 100).toStringAsFixed(0)}%',
                        color: palette.accent,
                        palette: palette,
                      ),
                      const SizedBox(height: 12),
                      _funnelRow(
                        label: '3. 完成精读打卡 (article_finish)',
                        count: snap.funnel.finishedArticles,
                        ratio: snap.funnel.overallFinishRate,
                        rateLabel:
                            '完读率 ${(snap.funnel.finishRateFromOpen * 100).toStringAsFixed(0)}%',
                        color: palette.success,
                        palette: palette,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),

                // Category breakdown
                _sectionCard(
                  palette: palette,
                  title: '分类阅读覆盖',
                  subtitle: '四大主题精读进展',
                  child: Column(
                    children: snap.categoryStats.map((stat) {
                      final meta = CategoryMeta.byKey(stat.category);
                      final ratio = stat.totalArticles == 0
                          ? 0.0
                          : stat.startedArticles / stat.totalArticles;
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 44,
                              child: Text(
                                meta.label,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: palette.inkPrimary,
                                ),
                              ),
                            ),
                            Expanded(
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(5),
                                child: LinearProgressIndicator(
                                  value: ratio,
                                  minHeight: 8,
                                  backgroundColor: palette.surfaceElevated,
                                  valueColor: AlwaysStoppedAnimation<Color>(
                                    meta.color,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Text(
                              '${stat.finishedArticles} 完读 / ${stat.totalArticles}',
                              style: TextStyle(
                                fontSize: 12,
                                color: palette.inkMuted,
                              ),
                            ),
                          ],
                        ),
                      );
                    }).toList(),
                  ),
                ),
                const SizedBox(height: 16),

                // SM-2 Vocabulary Mastery Breakdown Card
                _buildVocabMasteryCard(palette, snap.vocabMastery),
                const SizedBox(height: 16),

                // AI Quiz, Cache Efficiency & Audio/Bilingual Card
                _buildAiMetricsCard(palette, snap.aiStats),
                const SizedBox(height: 16),

                // Account & Settings Card
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: palette.surface,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: palette.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          CircleAvatar(
                            radius: 20,
                            backgroundColor: palette.accentSoft,
                            child: Text(
                              (auth.user?.displayName ?? 'R')[0].toUpperCase(),
                              style: TextStyle(
                                fontWeight: FontWeight.w800,
                                color: palette.accent,
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  auth.user?.displayName ?? 'Reader',
                                  style: TextStyle(
                                    fontSize: 15.5,
                                    fontWeight: FontWeight.w800,
                                    color: palette.inkPrimary,
                                  ),
                                ),
                                Text(
                                  auth.user?.email ?? '',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: palette.inkMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Text(
                            '队列 ${analytics.stats.pendingCount} 待报',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: palette.inkSecondary,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () =>
                                  ReaderSettingsSheet.show(context),
                              icon: const Icon(
                                Icons.palette_outlined,
                                size: 17,
                              ),
                              label: const Text('主题与排版'),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: palette.inkPrimary,
                                side: BorderSide(color: palette.border),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: OutlinedButton.icon(
                              key: const Key('logout_button'),
                              onPressed: () =>
                                  ref.read(authProvider.notifier).logout(),
                              icon: Icon(
                                Icons.logout_rounded,
                                size: 17,
                                color: palette.danger,
                              ),
                              label: Text(
                                '退出登录',
                                style: TextStyle(color: palette.danger),
                              ),
                              style: OutlinedButton.styleFrom(
                                side: BorderSide(
                                  color: palette.danger.withValues(alpha: 0.4),
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildVocabMasteryCard(LexiPalette palette, VocabMasteryStats stats) {
    final total = math.max(1, stats.totalWords);
    final masteredFlex = (stats.masteredCount * 100 / total).round();
    final learningFlex = (stats.learningCount * 100 / total).round();
    final dueFlex = (stats.dueNowCount * 100 / total).round();

    return Container(
      key: const Key('insights_vocab_mastery_card'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '生词本 SM-2 记忆分布',
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w800,
                        color: palette.inkPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '累计复习 ${stats.totalReviews} 次 · 记忆保持率 ${stats.recallSuccessPct.toStringAsFixed(0)}%',
                      style: TextStyle(fontSize: 12, color: palette.inkMuted),
                    ),
                  ],
                ),
              ),
              if (stats.totalWords > 0)
                FilledButton.tonal(
                  key: const Key('insights_open_flashcard_btn'),
                  onPressed: () async {
                    await Navigator.of(context).push(
                      InteractiveHeroPageRoute(
                        useSlideTransition: true,
                        builder: (_) => VocabFlashcardScreen(
                          onlyDue: stats.dueNowCount > 0,
                        ),
                      ),
                    );
                    if (mounted) _reload();
                  },
                  style: FilledButton.styleFrom(
                    backgroundColor: palette.accentSoft,
                    foregroundColor: palette.accent,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 6,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  child: const Text(
                    '闪卡复习',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 14),
          ClipRRect(
            borderRadius: BorderRadius.circular(7),
            child: SizedBox(
              height: 11,
              child: stats.totalWords == 0
                  ? Container(color: palette.surfaceElevated)
                  : Row(
                      children: [
                        if (masteredFlex > 0)
                          Expanded(
                            flex: masteredFlex,
                            child: Container(color: palette.success),
                          ),
                        if (learningFlex > 0)
                          Expanded(
                            flex: learningFlex,
                            child: Container(color: const Color(0xFF2563EB)),
                          ),
                        if (dueFlex > 0)
                          Expanded(
                            flex: dueFlex,
                            child: Container(color: palette.accent),
                          ),
                      ],
                    ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _miniStatPill(
                  palette,
                  label: '已掌握',
                  value: '${stats.masteredCount}',
                  color: palette.success,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _miniStatPill(
                  palette,
                  label: '巩固中',
                  value: '${stats.learningCount}',
                  color: const Color(0xFF2563EB),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _miniStatPill(
                  palette,
                  label: '待复习',
                  value: '${stats.dueNowCount}',
                  color: palette.accent,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildAiMetricsCard(LexiPalette palette, AiInsightStats stats) {
    return Container(
      key: const Key('insights_ai_metrics_card'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'AI 助读、听书与测验效能',
            style: TextStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w800,
              color: palette.inkPrimary,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            '聚合 ai_inference / quiz_submit / tts_listen / paragraph_translate 事件',
            style: TextStyle(fontSize: 12, color: palette.inkMuted),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: _miniStatPill(
                  palette,
                  label: 'AI 缓存命中',
                  value: stats.totalAiCalls == 0
                      ? '0%'
                      : '${(stats.cacheHitRate * 100).round()}%',
                  color: palette.success,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _miniStatPill(
                  palette,
                  label: 'AI 平均耗时',
                  value: '${stats.avgLatencyMs}ms',
                  color: const Color(0xFF2563EB),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: _miniStatPill(
                  palette,
                  label: '精读测验正确率',
                  value: stats.quizAttempts == 0
                      ? '--'
                      : '${stats.quizAccuracyPct.round()}% (${stats.quizAttempts}次)',
                  color: palette.accent,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _miniStatPill(
                  palette,
                  label: '听书 / 段落译文',
                  value:
                      '${stats.ttsSessions} / ${stats.paragraphTranslations}',
                  color: palette.warning,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _miniStatPill(
    LexiPalette palette, {
    required String label,
    required String value,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
      decoration: BoxDecoration(
        color: palette.background,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: palette.inkMuted,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Text(
            value,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              color: palette.inkPrimary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _kpiCard({
    required String title,
    required String value,
    required String unit,
    required IconData icon,
    required Color color,
    required LexiPalette palette,
  }) {
    return Container(
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 17, color: color),
              const SizedBox(width: 6),
              Text(
                title,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: palette.inkSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                value,
                style: TextStyle(
                  fontSize: 26,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.8,
                  color: palette.inkPrimary,
                ),
              ),
              const SizedBox(width: 4),
              Text(
                unit,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: palette.inkMuted,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _sectionCard({
    required LexiPalette palette,
    required String title,
    required String subtitle,
    required Widget child,
  }) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w800,
              color: palette.inkPrimary,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            subtitle,
            style: TextStyle(fontSize: 12, color: palette.inkMuted),
          ),
          const SizedBox(height: 16),
          child,
        ],
      ),
    );
  }

  Widget _funnelRow({
    required String label,
    required int count,
    required double ratio,
    required String rateLabel,
    required Color color,
    required LexiPalette palette,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: palette.inkPrimary,
                ),
              ),
            ),
            Text(
              '$count 篇 · $rateLabel',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: ratio.clamp(0.0, 1.0)),
          duration: const Duration(milliseconds: 520),
          curve: Curves.easeOutCubic,
          builder: (context, val, _) {
            return ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: val,
                minHeight: 10,
                backgroundColor: palette.surfaceElevated,
                valueColor: AlwaysStoppedAnimation<Color>(color),
              ),
            );
          },
        ),
      ],
    );
  }
}

class _SevenDayBarChart extends StatelessWidget {
  const _SevenDayBarChart({required this.points, required this.palette});

  final List<DailyDurationPoint> points;
  final LexiPalette palette;

  @override
  Widget build(BuildContext context) {
    final maxSec = points.fold<int>(60, (m, p) => math.max(m, p.readSeconds));

    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0.0, end: 1.0),
      duration: const Duration(milliseconds: 620),
      curve: Curves.easeOutQuart,
      builder: (context, progress, _) {
        return Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: points.map((pt) {
            final mins = (pt.readSeconds / 60.0);
            final barFraction = (pt.readSeconds / maxSec) * progress;
            final isToday = pt == points.last;
            return Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 5),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Text(
                      mins > 0 ? mins.toStringAsFixed(1) : '0',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: isToday ? palette.accent : palette.inkMuted,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Expanded(
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        child: Container(
                          width: double.infinity,
                          height: math.max(6, 112 * barFraction),
                          decoration: BoxDecoration(
                            color: isToday
                                ? palette.accent
                                : palette.accent.withValues(alpha: 0.34),
                            borderRadius: const BorderRadius.vertical(
                              top: Radius.circular(8),
                              bottom: Radius.circular(4),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      pt.shortLabel,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: isToday ? FontWeight.w700 : FontWeight.w500,
                        color: isToday ? palette.inkPrimary : palette.inkMuted,
                      ),
                    ),
                  ],
                ),
              ),
            );
          }).toList(),
        );
      },
    );
  }
}
