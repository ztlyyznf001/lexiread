/// SQLite schema definitions and ordered versioned migrations.
///
/// Current schema version is [kCurrentDbVersion] (v5):
/// - v1: Core 6 tables (`users`, `articles`, `reading_progress`, `vocabulary`,
///       `analytics_events`, `sync_outbox`) + operational indexes.
/// - v2: Adds `daily_reading_stats` rollup table + analytical composite indexes
///       for fast 7-day trend & funnel queries without full table scans.
/// - v3: Adds `articles_fts` (SQLite FTS5 virtual table) for sub-millisecond
///       offline full-text search + `search_history` table.
/// - v4: Adds `ai_word_cache` & `article_ai_enrichments` for persistent offline-first
///       GLM contextual word explanations, summaries, hybrid CEFR grading & quizzes.
/// - v5: Adds SM-2 spaced repetition columns (`ease_factor`, `interval_days`,
///       `review_count`, `next_review_at`, `last_reviewed_at`) to `vocabulary`
///       and persistent `paragraph_translations` bilingual cache.
const int kCurrentDbVersion = 5;

const List<String> kSchemaV1Statements = [
  '''
  CREATE TABLE IF NOT EXISTS users (
    id TEXT PRIMARY KEY,
    email TEXT NOT NULL UNIQUE,
    password_hash TEXT NOT NULL,
    display_name TEXT NOT NULL,
    access_token TEXT,
    token_expires_at INTEGER,
    last_login_at INTEGER NOT NULL,
    created_at INTEGER NOT NULL
  )
  ''',
  '''
  CREATE TABLE IF NOT EXISTS articles (
    id TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    subtitle TEXT NOT NULL,
    summary TEXT NOT NULL,
    category TEXT NOT NULL,
    difficulty TEXT NOT NULL,
    cover_asset TEXT NOT NULL,
    author TEXT NOT NULL,
    word_count INTEGER NOT NULL,
    estimated_minutes INTEGER NOT NULL,
    paragraphs_json TEXT NOT NULL,
    is_cached INTEGER NOT NULL DEFAULT 1,
    published_at TEXT NOT NULL,
    updated_at INTEGER NOT NULL
  )
  ''',
  '''
  CREATE TABLE IF NOT EXISTS reading_progress (
    user_id TEXT NOT NULL,
    article_id TEXT NOT NULL,
    progress_percent REAL NOT NULL DEFAULT 0.0,
    scroll_offset REAL NOT NULL DEFAULT 0.0,
    last_paragraph_index INTEGER NOT NULL DEFAULT 0,
    is_completed INTEGER NOT NULL DEFAULT 0,
    completed_at INTEGER,
    total_read_seconds INTEGER NOT NULL DEFAULT 0,
    version INTEGER NOT NULL DEFAULT 1,
    sync_status TEXT NOT NULL DEFAULT 'pending',
    updated_at INTEGER NOT NULL,
    PRIMARY KEY (user_id, article_id),
    FOREIGN KEY (article_id) REFERENCES articles(id) ON DELETE CASCADE
  )
  ''',
  '''
  CREATE TABLE IF NOT EXISTS vocabulary (
    id TEXT PRIMARY KEY,
    user_id TEXT NOT NULL,
    word TEXT NOT NULL,
    word_normalized TEXT NOT NULL,
    phonetic TEXT NOT NULL,
    part_of_speech TEXT NOT NULL,
    meaning_zh TEXT NOT NULL,
    meaning_en TEXT NOT NULL,
    example_sentence TEXT NOT NULL,
    article_id TEXT NOT NULL,
    paragraph_index INTEGER NOT NULL,
    context_sentence TEXT NOT NULL,
    is_deleted INTEGER NOT NULL DEFAULT 0,
    deleted_at INTEGER,
    version INTEGER NOT NULL DEFAULT 1,
    sync_status TEXT NOT NULL DEFAULT 'pending',
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL,
    UNIQUE (user_id, word_normalized, article_id),
    FOREIGN KEY (article_id) REFERENCES articles(id) ON DELETE CASCADE
  )
  ''',
  '''
  CREATE TABLE IF NOT EXISTS analytics_events (
    event_id TEXT PRIMARY KEY,
    event_name TEXT NOT NULL,
    user_id TEXT NOT NULL,
    device_id TEXT NOT NULL,
    session_id TEXT NOT NULL,
    app_version TEXT NOT NULL,
    platform TEXT NOT NULL,
    network_type TEXT NOT NULL,
    ts INTEGER NOT NULL,
    payload_json TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'pending',
    retry_count INTEGER NOT NULL DEFAULT 0,
    next_retry_at INTEGER NOT NULL DEFAULT 0,
    last_error TEXT,
    created_at INTEGER NOT NULL
  )
  ''',
  '''
  CREATE TABLE IF NOT EXISTS sync_outbox (
    mutation_id TEXT PRIMARY KEY,
    user_id TEXT NOT NULL,
    entity_type TEXT NOT NULL,
    entity_key TEXT NOT NULL,
    operation TEXT NOT NULL,
    payload_json TEXT NOT NULL,
    base_version INTEGER NOT NULL DEFAULT 1,
    status TEXT NOT NULL DEFAULT 'pending',
    retry_count INTEGER NOT NULL DEFAULT 0,
    next_retry_at INTEGER NOT NULL DEFAULT 0,
    last_error TEXT,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL
  )
  ''',
  'CREATE INDEX IF NOT EXISTS idx_articles_cat_diff ON articles (category, difficulty, published_at DESC)',
  'CREATE INDEX IF NOT EXISTS idx_progress_user_updated ON reading_progress (user_id, updated_at DESC)',
  'CREATE INDEX IF NOT EXISTS idx_progress_sync ON reading_progress (sync_status, updated_at)',
  'CREATE INDEX IF NOT EXISTS idx_vocab_user_active ON vocabulary (user_id, is_deleted, created_at DESC)',
  'CREATE INDEX IF NOT EXISTS idx_events_queue ON analytics_events (status, next_retry_at, ts)',
  'CREATE INDEX IF NOT EXISTS idx_outbox_pending ON sync_outbox (status, next_retry_at, created_at)',
];

const List<String> kSchemaV2MigrationStatements = [
  '''
  CREATE TABLE IF NOT EXISTS daily_reading_stats (
    user_id TEXT NOT NULL,
    read_date TEXT NOT NULL,
    read_seconds INTEGER NOT NULL DEFAULT 0,
    articles_finished INTEGER NOT NULL DEFAULT 0,
    words_collected INTEGER NOT NULL DEFAULT 0,
    updated_at INTEGER NOT NULL,
    PRIMARY KEY (user_id, read_date)
  )
  ''',
  'CREATE INDEX IF NOT EXISTS idx_events_name_ts ON analytics_events (event_name, ts DESC)',
  'CREATE INDEX IF NOT EXISTS idx_progress_completed ON reading_progress (user_id, is_completed, completed_at DESC)',
];

const List<String> kSchemaV3MigrationStatements = [
  '''
  CREATE VIRTUAL TABLE IF NOT EXISTS articles_fts USING fts5(
    article_id UNINDEXED,
    title,
    subtitle,
    summary,
    body,
    tokenize = 'unicode61'
  )
  ''',
  '''
  CREATE TABLE IF NOT EXISTS search_history (
    user_id TEXT NOT NULL,
    query TEXT NOT NULL,
    searched_at INTEGER NOT NULL,
    PRIMARY KEY (user_id, query)
  )
  ''',
  'CREATE INDEX IF NOT EXISTS idx_search_history_recent ON search_history (user_id, searched_at DESC)',
];

const List<String> kSchemaV4MigrationStatements = [
  '''
  CREATE TABLE IF NOT EXISTS ai_word_cache (
    word_normalized TEXT NOT NULL,
    context_hash TEXT NOT NULL,
    raw_word TEXT NOT NULL,
    context_sentence TEXT NOT NULL,
    contextual_meaning_zh TEXT NOT NULL,
    contextual_meaning_en TEXT NOT NULL,
    grammar_note TEXT NOT NULL,
    collocations_json TEXT NOT NULL,
    memory_tip TEXT NOT NULL,
    model TEXT NOT NULL,
    source TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    PRIMARY KEY (word_normalized, context_hash)
  )
  ''',
  '''
  CREATE TABLE IF NOT EXISTS article_ai_enrichments (
    article_id TEXT PRIMARY KEY,
    summary_zh TEXT NOT NULL,
    takeaways_json TEXT NOT NULL,
    cefr_level TEXT NOT NULL,
    cefr_rationale TEXT NOT NULL,
    flesch_kincaid_grade REAL NOT NULL,
    quiz_json TEXT NOT NULL,
    model TEXT NOT NULL,
    source TEXT NOT NULL,
    updated_at INTEGER NOT NULL,
    FOREIGN KEY (article_id) REFERENCES articles(id) ON DELETE CASCADE
  )
  ''',
  'CREATE INDEX IF NOT EXISTS idx_ai_word_cache_created ON ai_word_cache (created_at DESC)',
];

const List<String> kSchemaV5MigrationStatements = [
  'ALTER TABLE vocabulary ADD COLUMN ease_factor REAL NOT NULL DEFAULT 2.5',
  'ALTER TABLE vocabulary ADD COLUMN interval_days INTEGER NOT NULL DEFAULT 0',
  'ALTER TABLE vocabulary ADD COLUMN review_count INTEGER NOT NULL DEFAULT 0',
  'ALTER TABLE vocabulary ADD COLUMN next_review_at INTEGER NOT NULL DEFAULT 0',
  'ALTER TABLE vocabulary ADD COLUMN last_reviewed_at INTEGER',
  '''
  CREATE TABLE IF NOT EXISTS paragraph_translations (
    article_id TEXT NOT NULL,
    paragraph_index INTEGER NOT NULL,
    translation_zh TEXT NOT NULL,
    source TEXT NOT NULL,
    model TEXT NOT NULL,
    updated_at INTEGER NOT NULL,
    PRIMARY KEY (article_id, paragraph_index),
    FOREIGN KEY (article_id) REFERENCES articles(id) ON DELETE CASCADE
  )
  ''',
  'CREATE INDEX IF NOT EXISTS idx_vocab_due_review ON vocabulary (user_id, is_deleted, next_review_at)',
];
