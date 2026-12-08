import { DatabaseSync } from 'node:sqlite';

function formatMarkdownTable(rows) {
  if (!rows || rows.length === 0) return '_No rows returned._';
  const headers = Object.keys(rows[0]);
  const sep = headers.map(() => '---');
  const lines = [
    `| ${headers.join(' | ')} |`,
    `| ${sep.join(' | ')} |`,
    ...rows.map((r) => `| ${headers.map((h) => String(r[h] ?? '')).join(' | ')} |`),
  ];
  return lines.join('\n');
}

function seedDemoAnalyticsDb() {
  const db = new DatabaseSync(':memory:');
  db.exec(`
    CREATE TABLE analytics_events (
      event_id TEXT PRIMARY KEY,
      event_name TEXT NOT NULL,
      user_id TEXT NOT NULL,
      device_id TEXT NOT NULL,
      session_id TEXT NOT NULL,
      app_version TEXT NOT NULL,
      platform TEXT NOT NULL,
      network_type TEXT NOT NULL,
      ts INTEGER NOT NULL,
      payload_json TEXT NOT NULL
    );
  `);

  const now = Date.now();
  const day = 24 * 60 * 60 * 1000;
  const insert = db.prepare(
    'INSERT INTO analytics_events VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
  );

  const sampleEvents = [
    // Tech
    ['e1', 'article_list_expose', 'u1', 'd1', 's1', '1.0.0', 'ios', 'wifi', now - 4 * day, { article_id: 'art_tech_01', category: 'tech', difficulty: 'B2', position: 0, visible_ratio: 0.92, dwell_ms: 1400 }],
    ['e2', 'article_open', 'u1', 'd1', 's1', '1.0.0', 'ios', 'offline', now - 4 * day + 2000, { article_id: 'art_tech_01', category: 'tech', difficulty: 'B2', source: 'list', is_offline_hit: 1 }],
    ['e3', 'word_lookup', 'u1', 'd1', 's1', '1.0.0', 'ios', 'offline', now - 4 * day + 15000, { article_id: 'art_tech_01', word: 'pragmatic', paragraph_index: 1, dict_source: 'local_dict' }],
    ['e4', 'word_lookup', 'u1', 'd1', 's1', '1.0.0', 'ios', 'offline', now - 4 * day + 45000, { article_id: 'art_tech_01', word: 'idempotent', paragraph_index: 2, dict_source: 'local_dict' }],
    ['e5', 'read_duration', 'u1', 'd1', 's1', '1.0.0', 'ios', 'offline', now - 4 * day + 220000, { article_id: 'art_tech_01', duration_ms: 215000, max_scroll_depth: 1.0, current_depth: 1.0 }],
    ['e6', 'article_finish', 'u1', 'd1', 's1', '1.0.0', 'ios', 'offline', now - 4 * day + 221000, { article_id: 'art_tech_01', total_read_seconds: 215, word_collected_count: 2 }],
    ['e7', 'article_list_expose', 'u1', 'd1', 's2', '1.0.0', 'ios', 'wifi', now - 3 * day, { article_id: 'art_tech_02', category: 'tech', difficulty: 'B2', position: 1, visible_ratio: 0.85, dwell_ms: 950 }],
    ['e8', 'article_open', 'u1', 'd1', 's2', '1.0.0', 'ios', 'wifi', now - 3 * day + 3000, { article_id: 'art_tech_02', category: 'tech', difficulty: 'B2', source: 'list', is_offline_hit: 1 }],
    ['e9', 'read_duration', 'u1', 'd1', 's2', '1.0.0', 'ios', 'wifi', now - 3 * day + 140000, { article_id: 'art_tech_02', duration_ms: 135000, max_scroll_depth: 0.62, current_depth: 0.62 }],

    // Business
    ['e10', 'article_list_expose', 'u1', 'd1', 's3', '1.0.0', 'ios', 'offline', now - 2 * day, { article_id: 'art_biz_03', category: 'business', difficulty: 'B2', position: 0, visible_ratio: 0.90, dwell_ms: 1200 }],
    ['e11', 'article_open', 'u1', 'd1', 's3', '1.0.0', 'ios', 'offline', now - 2 * day + 4000, { article_id: 'art_biz_03', category: 'business', difficulty: 'B2', source: 'list', is_offline_hit: 1 }],
    ['e12', 'word_lookup', 'u1', 'd1', 's3', '1.0.0', 'ios', 'offline', now - 2 * day + 20000, { article_id: 'art_biz_03', word: 'cohort', paragraph_index: 1, dict_source: 'local_dict' }],
    ['e13', 'read_duration', 'u1', 'd1', 's3', '1.0.0', 'ios', 'offline', now - 2 * day + 340000, { article_id: 'art_biz_03', duration_ms: 340000, max_scroll_depth: 0.99, current_depth: 0.99 }],
    ['e14', 'article_finish', 'u1', 'd1', 's3', '1.0.0', 'ios', 'offline', now - 2 * day + 341000, { article_id: 'art_biz_03', total_read_seconds: 340, word_collected_count: 1 }],
    ['e15', 'article_list_expose', 'u1', 'd1', 's3', '1.0.0', 'ios', 'offline', now - 2 * day + 500000, { article_id: 'art_biz_06', category: 'business', difficulty: 'C1', position: 2, visible_ratio: 0.78, dwell_ms: 700 }],

    // Culture
    ['e16', 'article_list_expose', 'u1', 'd1', 's4', '1.0.0', 'ios', 'wifi', now - 1 * day, { article_id: 'art_cul_01', category: 'culture', difficulty: 'B1', position: 0, visible_ratio: 0.96, dwell_ms: 1100 }],
    ['e17', 'article_open', 'u1', 'd1', 's4', '1.0.0', 'ios', 'wifi', now - 1 * day + 2000, { article_id: 'art_cul_01', category: 'culture', difficulty: 'B1', source: 'list', is_offline_hit: 1 }],
    ['e18', 'word_lookup', 'u1', 'd1', 's4', '1.0.0', 'ios', 'wifi', now - 1 * day + 30000, { article_id: 'art_cul_01', word: 'serendipity', paragraph_index: 1, dict_source: 'local_dict' }],
    ['e19', 'read_duration', 'u1', 'd1', 's4', '1.0.0', 'ios', 'wifi', now - 1 * day + 290000, { article_id: 'art_cul_01', duration_ms: 285000, max_scroll_depth: 1.0, current_depth: 1.0 }],
    ['e20', 'article_finish', 'u1', 'd1', 's4', '1.0.0', 'ios', 'wifi', now - 1 * day + 291000, { article_id: 'art_cul_01', total_read_seconds: 285, word_collected_count: 1 }],

    // Daily
    ['e21', 'article_list_expose', 'u1', 'd1', 's5', '1.0.0', 'ios', 'offline', now - 3600000, { article_id: 'art_day_01', category: 'daily', difficulty: 'A2', position: 0, visible_ratio: 0.91, dwell_ms: 820 }],
    ['e22', 'article_open', 'u1', 'd1', 's5', '1.0.0', 'ios', 'offline', now - 3590000, { article_id: 'art_day_01', category: 'daily', difficulty: 'A2', source: 'list', is_offline_hit: 1 }],
    ['e23', 'read_duration', 'u1', 'd1', 's5', '1.0.0', 'ios', 'offline', now - 3400000, { article_id: 'art_day_01', duration_ms: 190000, max_scroll_depth: 0.84, current_depth: 0.84 }],
    ['e24', 'article_list_expose', 'u1', 'd1', 's5', '1.0.0', 'ios', 'offline', now - 3300000, { article_id: 'art_day_02', category: 'daily', difficulty: 'A2', position: 1, visible_ratio: 0.72, dwell_ms: 680 }],

    // AI Inference & Quiz comprehension telemetry
    ['e25', 'ai_inference', 'u1', 'd1', 's1', '1.0.0', 'ios', 'wifi', now - 4 * day + 16000, { feature: 'word_explain', model: 'glm-4-flash', source: 'glm_server', cache_hit: 0, latency_ms: 480, total_tokens: 185, fallback_used: 0, article_id: 'art_tech_01' }],
    ['e26', 'ai_inference', 'u1', 'd1', 's1', '1.0.0', 'ios', 'offline', now - 4 * day + 24000, { feature: 'word_explain', model: 'glm-4-flash', source: 'glm_server', cache_hit: 1, latency_ms: 2, total_tokens: 0, fallback_used: 0, article_id: 'art_tech_01' }],
    ['e27', 'ai_inference', 'u1', 'd1', 's3', '1.0.0', 'ios', 'wifi', now - 2 * day + 5000, { feature: 'article_enrich', model: 'glm-4-flash', source: 'glm_server', cache_hit: 0, latency_ms: 1420, total_tokens: 860, fallback_used: 0, article_id: 'art_biz_03' }],
    ['e28', 'quiz_submit', 'u1', 'd1', 's1', '1.0.0', 'ios', 'offline', now - 4 * day + 260000, { article_id: 'art_tech_01', difficulty: 'B2', score: 3, total_questions: 3, passed: 1, duration_ms: 34000, source: 'glm_server' }],
    ['e29', 'quiz_submit', 'u1', 'd1', 's4', '1.0.0', 'ios', 'wifi', now - 1 * day + 320000, { article_id: 'art_cul_01', difficulty: 'B1', score: 2, total_questions: 3, passed: 1, duration_ms: 29000, source: 'offline_rule' }],

    // SM-2 Vocabulary Flashcard Reviews, Offline Audio Listen & Paragraph Translation
    ['e30', 'vocab_review', 'u1', 'd1', 's4', '1.0.0', 'ios', 'offline', now - 1 * day + 410000, { word: 'pragmatic', rating: 'good', new_interval_days: 6, ease_factor: 2.5, review_count: 2, response_ms: 2300 }],
    ['e31', 'vocab_review', 'u1', 'd1', 's4', '1.0.0', 'ios', 'offline', now - 1 * day + 418000, { word: 'idempotent', rating: 'hard', new_interval_days: 3, ease_factor: 2.36, review_count: 2, response_ms: 4800 }],
    ['e32', 'vocab_review', 'u1', 'd1', 's5', '1.0.0', 'ios', 'offline', now - 3200000, { word: 'serendipity', rating: 'easy', new_interval_days: 4, ease_factor: 2.6, review_count: 1, response_ms: 1650 }],
    ['e33', 'vocab_review', 'u1', 'd1', 's5', '1.0.0', 'ios', 'offline', now - 3180000, { word: 'cohort', rating: 'again', new_interval_days: 1, ease_factor: 2.3, review_count: 0, response_ms: 5200 }],
    ['e34', 'tts_listen', 'u1', 'd1', 's5', '1.0.0', 'ios', 'offline', now - 3100000, { article_id: 'art_day_01', paragraphs_played: 4, speed_rate: 1.0, duration_ms: 46000 }],
    ['e35', 'paragraph_translate', 'u1', 'd1', 's5', '1.0.0', 'ios', 'offline', now - 3050000, { article_id: 'art_day_01', paragraph_index: 0, source: 'offline_rule', cache_hit: 0, latency_ms: 3 }],
  ];

  for (const e of sampleEvents) {
    insert.run(
      e[0],
      e[1],
      e[2],
      e[3],
      e[4],
      e[5],
      e[6],
      e[7],
      e[8],
      JSON.stringify(e[9]),
    );
  }
  return db;
}

const arg = process.argv[2] || '--demo';
const db = arg === '--demo' ? seedDemoAnalyticsDb() : new DatabaseSync(arg);

const QUERIES = [
  {
    title: 'Query 1: 近 7 日每日有效阅读时长分布 & 日活跃会话数',
    sql: `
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
      ORDER BY read_date ASC;
    `,
  },
  {
    title: 'Query 2: 文章「列表有效曝光 → 文章打开 → 完成精读」转化漏斗（按分类下钻）',
    sql: `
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
        ROUND(CASE WHEN COUNT(DISTINCT e.article_id) = 0 THEN 0 ELSE 100.0 * COUNT(DISTINCT o.article_id) / COUNT(DISTINCT e.article_id) END, 1) AS open_ctr_pct,
        ROUND(CASE WHEN COUNT(DISTINCT o.article_id) = 0 THEN 0 ELSE 100.0 * COUNT(DISTINCT f.article_id) / COUNT(DISTINCT o.article_id) END, 1) AS finish_rate_pct
      FROM exposed e
      LEFT JOIN opened o ON o.article_id = e.article_id
      LEFT JOIN finished f ON f.article_id = o.article_id
      GROUP BY COALESCE(e.category, o.category, 'unknown')
      ORDER BY exposed_articles DESC;
    `,
  },
  {
    title: 'Query 3: 离线缓存命中率 & 不同难度文章取词密度与完读关联分析',
    sql: `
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
      ORDER BY o.difficulty ASC;
    `,
  },
  {
    title: 'Query 4: GLM AI 缓存命中率、Token 成本与阅读理解测验达标率',
    sql: `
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
      ORDER BY dimension ASC;
    `,
  },
  {
    title: 'Query 5: SM-2 生词闪卡记忆保持率与评分分布',
    sql: `
      SELECT
        COALESCE(json_extract(payload_json, '$.rating'), 'unknown') AS rating,
        COUNT(*) AS review_cnt,
        ROUND(AVG(CAST(json_extract(payload_json, '$.new_interval_days') AS REAL)), 1) AS avg_next_interval_days,
        ROUND(AVG(CAST(json_extract(payload_json, '$.ease_factor') AS REAL)), 2) AS avg_ease_factor,
        ROUND(AVG(CAST(json_extract(payload_json, '$.response_ms') AS REAL)), 0) AS avg_response_ms
      FROM analytics_events
      WHERE event_name = 'vocab_review'
      GROUP BY rating
      ORDER BY review_cnt DESC;
    `,
  },
];

console.log(`# LexiRead Analytics Report (${arg === '--demo' ? 'Seeded Demo Snapshot' : arg})\n`);
for (const q of QUERIES) {
  console.log(`## ${q.title}\n`);
  const rows = db.prepare(q.sql).all();
  console.log(formatMarkdownTable(rows));
  console.log('');
}
