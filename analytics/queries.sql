-- ============================================================================
-- LexiRead Analytics SQL Suite (SQLite 3.38+ with JSON1)
-- Applicable to both the client `lexiread.db` and the local sync server DB.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- Query 1: 近 7 日每日有效阅读时长分布 & 日活跃会话数
-- 口径：基于前台可见 + 停留>=3s 产出的 `read_duration` 事件，按自然日聚合总时长、
--       单次平均停留时长及去重 session 数。
-- ----------------------------------------------------------------------------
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

-- ----------------------------------------------------------------------------
-- Query 2: 文章「列表有效曝光 → 文章打开 → 完成精读」转化漏斗（按分类下钻）
-- 口径：曝光须满足可见面积>=50% 且停留>=500ms；按 (category, article_id) 去重计算
--       点击率 (Open/Expose) 与完读率 (Finish/Open)。
-- ----------------------------------------------------------------------------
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
  SELECT
    o.category,
    f.article_id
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
ORDER BY exposed_articles DESC;

-- ----------------------------------------------------------------------------
-- Query 3: 离线缓存命中率 & 不同难度文章的取词密度与完读关联分析
-- 业务价值：验证离线优先体验覆盖率，并洞察难度分级对学习者查词摩擦与完读率的影响。
-- ----------------------------------------------------------------------------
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

-- ----------------------------------------------------------------------------
-- Query 4: GLM AI 推理缓存命中率、Token 成本与阅读理解测验达标率（反向校验 CEFR 分级）
-- 业务价值：量化 AI 缓存降本效果，并通过各难度理解测验正确率验证 CEFR 分级准确度。
-- ----------------------------------------------------------------------------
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

-- ----------------------------------------------------------------------------
-- Query 5: 生词本 SM-2 闪卡记忆保持率与评分分布
-- 业务价值：量化艾宾浩斯间隔复习闭环效果，分析遗忘/模糊/认识/熟练分布与平均反应时长。
-- ----------------------------------------------------------------------------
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
