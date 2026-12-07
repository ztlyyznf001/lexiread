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

class SqlReportTable {
  const SqlReportTable({
    required this.title,
    required this.subtitle,
    required this.sql,
    required this.columns,
    required this.rows,
    required this.queryMs,
  });

  final String title;
  final String subtitle;
  final String sql;
  final List<String> columns;
  final List<List<String>> rows;
  final double queryMs;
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

  /// Executes the exact 3 analytical SQL queries from `analytics/queries.sql`
  /// directly against the live on-device SQLite `analytics_events` table.
  Future<List<SqlReportTable>> runLiveSqlReports() async {
    final db = await _db.database;
    final specs = <({String title, String subtitle, String sql})>[
      (
        title: 'Query 1 · 近 7 日阅读时长与活跃会话',
        subtitle: '基于 read_duration 事件按自然日聚合有效阅读分钟数与去重 session 数',
        sql: r'''
SELECT
  date(ts / 1000, 'unixepoch', 'localtime') AS read_date,
  COUNT(DISTINCT session_id) AS active_sessions,
  COUNT(*) AS read_heartbeats,
  ROUND(SUM(CAST(json_extract(payload_json, '$.duration_ms') AS REAL)) / 60000.0, 2) AS total_read_minutes,
  ROUND(AVG(CAST(json_extract(payload_json, '$.duration_ms') AS REAL)) / 1000.0, 1) AS avg_segment_seconds
FROM analytics_events
WHERE event_name = 'read_duration'
  AND ts >= (strftime('%s', 'now', '-7 days') * 1000)
GROUP BY read_date
ORDER BY read_date ASC
''',
      ),
      (
        title: 'Query 2 · 曝光 → 打开 → 完读转化漏斗（按分类）',
        subtitle:
            '按 (category, article_id) 去重计算点击率 open_ctr_pct 与完读率 finish_rate_pct',
        sql: r'''
WITH exposed AS (
  SELECT
    json_extract(payload_json, '$.category') AS category,
    json_extract(payload_json, '$.article_id') AS article_id
  FROM analytics_events
  WHERE event_name = 'article_list_expose'
  GROUP BY category, article_id
),
opened AS (
  SELECT
    json_extract(payload_json, '$.category') AS category,
    json_extract(payload_json, '$.article_id') AS article_id
  FROM analytics_events
  WHERE event_name = 'article_open'
  GROUP BY category, article_id
),
finished AS (
  SELECT o.category, f.article_id
  FROM (
    SELECT DISTINCT json_extract(payload_json, '$.article_id') AS article_id
    FROM analytics_events
    WHERE event_name = 'article_finish'
  ) f
  JOIN opened o ON o.article_id = f.article_id
)
SELECT
  COALESCE(e.category, o.category, 'unknown') AS category,
  COUNT(DISTINCT e.article_id) AS exposed_articles,
  COUNT(DISTINCT o.article_id) AS opened_articles,
  COUNT(DISTINCT f.article_id) AS finished_articles,
  ROUND(
    CASE WHEN COUNT(DISTINCT e.article_id) = 0 THEN 0
         ELSE 100.0 * COUNT(DISTINCT o.article_id) / COUNT(DISTINCT e.article_id)
    END, 1
  ) AS open_ctr_pct,
  ROUND(
    CASE WHEN COUNT(DISTINCT o.article_id) = 0 THEN 0
         ELSE 100.0 * COUNT(DISTINCT f.article_id) / COUNT(DISTINCT o.article_id)
    END, 1
  ) AS finish_rate_pct
FROM exposed e
LEFT JOIN opened o ON o.article_id = e.article_id
LEFT JOIN finished f ON f.article_id = o.article_id
GROUP BY COALESCE(e.category, o.category, 'unknown')
ORDER BY exposed_articles DESC
''',
      ),
      (
        title: 'Query 3 · 离线命中率 & 难度与查词密度关联',
        subtitle: '按 CEFR 难度分层对比离线缓存命中率、单次查词密度与完读篇数',
        sql: r'''
WITH opens AS (
  SELECT
    json_extract(payload_json, '$.article_id') AS article_id,
    json_extract(payload_json, '$.difficulty') AS difficulty,
    CAST(json_extract(payload_json, '$.is_offline_hit') AS INTEGER) AS is_offline_hit
  FROM analytics_events
  WHERE event_name = 'article_open'
),
lookups AS (
  SELECT
    json_extract(payload_json, '$.article_id') AS article_id,
    COUNT(*) AS lookup_cnt
  FROM analytics_events
  WHERE event_name = 'word_lookup'
  GROUP BY article_id
),
finishes AS (
  SELECT DISTINCT json_extract(payload_json, '$.article_id') AS article_id
  FROM analytics_events
  WHERE event_name = 'article_finish'
)
SELECT
  o.difficulty,
  COUNT(*) AS total_opens,
  ROUND(100.0 * SUM(o.is_offline_hit) / COUNT(*), 1) AS offline_hit_pct,
  ROUND(AVG(COALESCE(l.lookup_cnt, 0)), 2) AS avg_lookups_per_open,
  COUNT(DISTINCT f.article_id) AS finished_articles
FROM opens o
LEFT JOIN lookups l ON l.article_id = o.article_id
LEFT JOIN finishes f ON f.article_id = o.article_id
GROUP BY o.difficulty
ORDER BY o.difficulty ASC
''',
      ),
      (
        title: 'Query 4 · GLM AI 缓存命中率、Token 成本与理解测验达标率',
        subtitle: '追踪 AI 推理缓存降本效率，并用测验达标率反向校验各难度 CEFR 分级',
        sql: r'''
WITH ai_perf AS (
  SELECT
    json_extract(payload_json, '$.feature') AS dimension,
    COUNT(*) AS total_calls,
    ROUND(100.0 * SUM(CASE WHEN json_extract(payload_json, '$.cache_hit') = 1 THEN 1 ELSE 0 END) / COUNT(*), 1) AS cache_hit_pct,
    ROUND(AVG(CAST(json_extract(payload_json, '$.latency_ms') AS REAL)), 1) AS avg_latency_ms,
    COALESCE(SUM(CAST(json_extract(payload_json, '$.total_tokens') AS INTEGER)), 0) AS total_tokens,
    NULL AS quiz_pass_pct
  FROM analytics_events
  WHERE event_name = 'ai_inference'
  GROUP BY dimension
),
quiz_perf AS (
  SELECT
    'quiz_' || COALESCE(json_extract(payload_json, '$.difficulty'), 'unknown') AS dimension,
    COUNT(*) AS total_calls,
    NULL AS cache_hit_pct,
    ROUND(AVG(CAST(json_extract(payload_json, '$.duration_ms') AS REAL)), 1) AS avg_latency_ms,
    0 AS total_tokens,
    ROUND(100.0 * SUM(CASE WHEN json_extract(payload_json, '$.passed') = 1 THEN 1 ELSE 0 END) / COUNT(*), 1) AS quiz_pass_pct
  FROM analytics_events
  WHERE event_name = 'quiz_submit'
  GROUP BY dimension
)
SELECT * FROM ai_perf
UNION ALL
SELECT * FROM quiz_perf
ORDER BY dimension ASC
''',
      ),
    ];

    final reports = <SqlReportTable>[];
    for (final spec in specs) {
      final sw = Stopwatch()..start();
      final rawRows = await db.rawQuery(spec.sql);
      sw.stop();

      final columns = rawRows.isEmpty
          ? const <String>[]
          : rawRows.first.keys.toList(growable: false);
      final rows = rawRows
          .map(
            (r) => columns
                .map((c) => r[c] == null ? '-' : '${r[c]}')
                .toList(growable: false),
          )
          .toList(growable: false);

      reports.add(
        SqlReportTable(
          title: spec.title,
          subtitle: spec.subtitle,
          sql: spec.sql.trim(),
          columns: columns,
          rows: rows,
          queryMs: sw.elapsedMicroseconds / 1000.0,
        ),
      );
    }
    return reports;
  }
}
