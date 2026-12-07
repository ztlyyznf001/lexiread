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

/// High-speed on-device analytical SQL queries powering the Insights Dashboard:
/// - Revision-keyed in-memory snapshot cache (invalidated automatically on any DB write)
/// - Parallel query execution + single-pass conditional aggregation over `analytics_events`
class InsightsRepository {
  InsightsRepository({required AppDatabase db}) : _db = db;

  final AppDatabase _db;

  String? _cachedUserId;
  int _cachedRevision = -1;
  InsightsSnapshot? _cachedSnapshot;

  Future<InsightsSnapshot> loadSnapshot(
    String userId, {
    bool forceRefresh = false,
  }) async {
    if (!forceRefresh &&
        _cachedSnapshot != null &&
        _cachedUserId == userId &&
        _cachedRevision == _db.dataRevision) {
      return _cachedSnapshot!;
    }

    final db = await _db.database;

    // Run independent analytical queries concurrently & merge funnel + offline-hit
    // into ONE single-pass scan over analytics_events.
    final results = await Future.wait<List<Map<String, Object?>>>([
      // [0] Totals + vocab count combined in 1 query
      db.rawQuery(
        '''
        SELECT
          (SELECT COALESCE(SUM(total_read_seconds), 0) FROM reading_progress WHERE user_id = ?) AS total_sec,
          (SELECT COALESCE(SUM(CASE WHEN is_completed = 1 THEN 1 ELSE 0 END), 0) FROM reading_progress WHERE user_id = ?) AS finished_cnt,
          (SELECT COUNT(*) FROM vocabulary WHERE user_id = ? AND is_deleted = 0) AS vocab_cnt
        ''',
        [userId, userId, userId],
      ),
      // [1] Daily reading stats for 7-day trend & streak
      db.query(
        'daily_reading_stats',
        where: 'user_id = ?',
        whereArgs: [userId],
        orderBy: 'read_date DESC',
        limit: 30,
      ),
      // [2] Single-pass funnel + offline hit rate over analytics_events
      db.rawQuery(
        '''
        SELECT
          COUNT(DISTINCT CASE WHEN event_name = 'article_list_expose' THEN json_extract(payload_json, '\$.article_id') END) AS exposed_cnt,
          COUNT(DISTINCT CASE WHEN event_name = 'article_open' THEN json_extract(payload_json, '\$.article_id') END) AS opened_cnt,
          COUNT(DISTINCT CASE WHEN event_name = 'article_finish' THEN json_extract(payload_json, '\$.article_id') END) AS finished_evt_cnt,
          SUM(CASE WHEN event_name = 'article_open' THEN 1 ELSE 0 END) AS total_opens,
          SUM(CASE WHEN event_name = 'article_open' AND json_extract(payload_json, '\$.is_offline_hit') = 1 THEN 1 ELSE 0 END) AS offline_hits
        FROM analytics_events
        WHERE user_id = ?
          AND event_name IN ('article_list_expose', 'article_open', 'article_finish')
        ''',
        [userId],
      ),
      // [3] Category breakdown
      db.rawQuery(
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
      ),
    ]);

    final totals = results[0].first;
    final totalSec = (totals['total_sec'] as int?) ?? 0;
    final completedCnt = (totals['finished_cnt'] as int?) ?? 0;
    final vocabCnt = (totals['vocab_cnt'] as int?) ?? 0;

    final today = DateTime.now();
    final dailyRows = results[1];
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

    final evtSummary = results[2].first;
    int exposed = (evtSummary['exposed_cnt'] as int?) ?? 0;
    int opened = (evtSummary['opened_cnt'] as int?) ?? 0;
    final int finished = (evtSummary['finished_evt_cnt'] as int?) ?? 0;
    if (opened > exposed) exposed = opened;
    if (finished > opened) opened = finished;

    final totalOpens = (evtSummary['total_opens'] as int?) ?? 0;
    final offlineHits = (evtSummary['offline_hits'] as int?) ?? 0;
    final offlineHitRate = totalOpens == 0 ? 1.0 : offlineHits / totalOpens;

    final catStats = results[3]
        .map(
          (r) => CategoryProgressStat(
            category: r['category'] as String,
            totalArticles: (r['total_articles'] as int?) ?? 0,
            startedArticles: (r['started_articles'] as int?) ?? 0,
            finishedArticles: (r['finished_articles'] as int?) ?? 0,
          ),
        )
        .toList(growable: false);

    final snapshot = InsightsSnapshot(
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

    _cachedUserId = userId;
    _cachedRevision = _db.dataRevision;
    _cachedSnapshot = snapshot;
    return snapshot;
  }
}
