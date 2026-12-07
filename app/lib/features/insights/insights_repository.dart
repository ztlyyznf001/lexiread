import '../../core/db/app_database.dart';

class DailyDurationPoint {
  const DailyDurationPoint({
    required this.dateKey,
    required this.shortLabel,
    required this.readSeconds,
    required this.articlesFinished,
  });

  final String dateKey;
  final String shortLabel;
  final int readSeconds;
  final int articlesFinished;
}

class FunnelMetrics {
  const FunnelMetrics({
    required this.exposedArticles,
    required this.openedArticles,
    required this.finishedArticles,
  });

  final int exposedArticles;
  final int openedArticles;
  final int finishedArticles;

  double get openRate => exposedArticles == 0
      ? 0.0
      : (openedArticles / exposedArticles).clamp(0.0, 1.0);
  double get finishRateFromOpen => openedArticles == 0
      ? 0.0
      : (finishedArticles / openedArticles).clamp(0.0, 1.0);
  double get overallFinishRate => exposedArticles == 0
      ? 0.0
      : (finishedArticles / exposedArticles).clamp(0.0, 1.0);
}

class CategoryProgressStat {
  const CategoryProgressStat({
    required this.category,
    required this.totalArticles,
    required this.startedArticles,
    required this.finishedArticles,
  });

  final String category;
  final int totalArticles;
  final int startedArticles;
  final int finishedArticles;
}

class InsightsSnapshot {
  const InsightsSnapshot({
    this.streakDays = 1,
    this.totalReadSeconds = 0,
    this.completedArticles = 0,
    this.totalVocabCount = 0,
    this.offlineHitRate = 1.0,
    this.last7Days = const [],
    this.funnel = const FunnelMetrics(
      exposedArticles: 0,
      openedArticles: 0,
      finishedArticles: 0,
    ),
    this.categoryStats = const [],
  });

  final int streakDays;
  final int totalReadSeconds;
  final int completedArticles;
  final int totalVocabCount;
  final double offlineHitRate;
  final List<DailyDurationPoint> last7Days;
  final FunnelMetrics funnel;
  final List<CategoryProgressStat> categoryStats;
}

/// On-device analytical SQL queries powering the Insights Dashboard.
class InsightsRepository {
  InsightsRepository({required AppDatabase db}) : _db = db;

  final AppDatabase _db;

  Future<InsightsSnapshot> loadSnapshot(String userId) async {
    final db = await _db.database;

    // 1. Totals
    final progTotals = await db.rawQuery(
      '''
      SELECT
        COALESCE(SUM(total_read_seconds), 0) AS total_sec,
        COALESCE(SUM(CASE WHEN is_completed = 1 THEN 1 ELSE 0 END), 0) AS finished_cnt
      FROM reading_progress
      WHERE user_id = ?
      ''',
      [userId],
    );
    final totalSec = (progTotals.first['total_sec'] as int?) ?? 0;
    final completedCnt = (progTotals.first['finished_cnt'] as int?) ?? 0;

    final vocabRow = await db.rawQuery(
      'SELECT COUNT(*) AS cnt FROM vocabulary WHERE user_id = ? AND is_deleted = 0',
      [userId],
    );
    final vocabCnt = (vocabRow.first['cnt'] as int?) ?? 0;

    // 2. Last 7 days daily reading duration chart
    final today = DateTime.now();
    final dailyRows = await db.query(
      'daily_reading_stats',
      where: 'user_id = ?',
      whereArgs: [userId],
      orderBy: 'read_date DESC',
      limit: 30,
    );
    final byDate = <String, Map<String, Object?>>{
      for (final r in dailyRows) r['read_date'] as String: r,
    };

    final points = <DailyDurationPoint>[];
    for (int i = 6; i >= 0; i--) {
      final dt = today.subtract(Duration(days: i));
      final key = AppDatabase.formatDateKey(dt);
      final row = byDate[key];
      points.add(
        DailyDurationPoint(
          dateKey: key,
          shortLabel: '${dt.month}/${dt.day}',
          readSeconds: (row?['read_seconds'] as int?) ?? 0,
          articlesFinished: (row?['articles_finished'] as int?) ?? 0,
        ),
      );
    }

    // Compute streak
    int streak = 0;
    DateTime cursor = DateTime(today.year, today.month, today.day);
    if (!byDate.containsKey(AppDatabase.formatDateKey(cursor))) {
      cursor = cursor.subtract(const Duration(days: 1));
    }
    while (byDate.containsKey(AppDatabase.formatDateKey(cursor))) {
      final row = byDate[AppDatabase.formatDateKey(cursor)]!;
      if (((row['read_seconds'] as int?) ?? 0) > 0 ||
          ((row['articles_finished'] as int?) ?? 0) > 0) {
        streak++;
        cursor = cursor.subtract(const Duration(days: 1));
      } else {
        break;
      }
    }

    // 3. Expose -> Open -> Finish funnel directly from local analytics_events SQLite table
    final funnelRows = await db.rawQuery(
      '''
      SELECT
        event_name,
        COUNT(DISTINCT json_extract(payload_json, '\$.article_id')) AS distinct_articles
      FROM analytics_events
      WHERE user_id = ?
        AND event_name IN ('article_list_expose', 'article_open', 'article_finish')
      GROUP BY event_name
      ''',
      [userId],
    );
    int exposed = 0;
    int opened = 0;
    int finished = 0;
    for (final row in funnelRows) {
      final name = row['event_name'] as String;
      final cnt = (row['distinct_articles'] as int?) ?? 0;
      if (name == 'article_list_expose') exposed = cnt;
      if (name == 'article_open') opened = cnt;
      if (name == 'article_finish') finished = cnt;
    }
    // Ensure monotonic visual consistency if user jumped directly from vocab
    if (opened > exposed) exposed = opened;
    if (finished > opened) opened = finished;

    // 4. Offline hit rate across article_open events
    final offlineRows = await db.rawQuery(
      '''
      SELECT
        COUNT(*) AS total_opens,
        SUM(CASE WHEN json_extract(payload_json, '\$.is_offline_hit') = 1 THEN 1 ELSE 0 END) AS offline_hits
      FROM analytics_events
      WHERE user_id = ? AND event_name = 'article_open'
      ''',
      [userId],
    );
    final totalOpens = (offlineRows.first['total_opens'] as int?) ?? 0;
    final offlineHits = (offlineRows.first['offline_hits'] as int?) ?? 0;
    final offlineHitRate = totalOpens == 0 ? 1.0 : offlineHits / totalOpens;

    // 5. Category breakdown
    final catRows = await db.rawQuery(
      '''
      SELECT
        a.category,
        COUNT(a.id) AS total_articles,
        SUM(CASE WHEN p.progress_percent > 0 THEN 1 ELSE 0 END) AS started_articles,
        SUM(CASE WHEN p.is_completed = 1 THEN 1 ELSE 0 END) AS finished_articles
      FROM articles a
      LEFT JOIN reading_progress p
        ON p.article_id = a.id AND p.user_id = ?
      GROUP BY a.category
      ORDER BY finished_articles DESC, started_articles DESC
      ''',
      [userId],
    );

    final catStats = catRows
        .map(
          (r) => CategoryProgressStat(
            category: r['category'] as String,
            totalArticles: (r['total_articles'] as int?) ?? 0,
            startedArticles: (r['started_articles'] as int?) ?? 0,
            finishedArticles: (r['finished_articles'] as int?) ?? 0,
          ),
        )
        .toList();

    return InsightsSnapshot(
      streakDays: streak == 0 ? 1 : streak,
      totalReadSeconds: totalSec,
      completedArticles: completedCnt,
      totalVocabCount: vocabCnt,
      offlineHitRate: offlineHitRate,
      last7Days: points,
      funnel: FunnelMetrics(
        exposedArticles: exposed,
        openedArticles: opened,
        finishedArticles: finished,
      ),
      categoryStats: catStats,
    );
  }
}
