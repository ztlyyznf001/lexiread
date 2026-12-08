import http from 'node:http';
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { DatabaseSync } from 'node:sqlite';

const PASSWORD_SALT = 'lexiread_offline_salt_v1';
const JWT_SECRET = 'lexiread_local_hmac_secret_2026';
const TOKEN_TTL_MS = 30 * 24 * 60 * 60 * 1000;

function hashPassword(raw) {
  return crypto
    .createHash('sha256')
    .update(`${PASSWORD_SALT}::${raw}`)
    .digest('hex');
}

function base64UrlEncode(input) {
  const buf = Buffer.isBuffer(input) ? input : Buffer.from(input, 'utf8');
  return buf.toString('base64url');
}

function signHmac(data) {
  return crypto
    .createHmac('sha256', JWT_SECRET)
    .update(data)
    .digest('base64url');
}

function verifyJwt(token) {
  if (typeof token !== 'string') return null;
  const parts = token.split('.');
  if (parts.length !== 3) return null;
  const [header, payload, rawSig] = parts;
  const expectedSig = signHmac(`${header}.${payload}`);
  const providedSig = rawSig.replace(/=+$/g, '');
  const expectedBuf = Buffer.from(expectedSig, 'utf8');
  const providedBuf = Buffer.from(providedSig, 'utf8');
  if (expectedBuf.length !== providedBuf.length) return null;
  if (!crypto.timingSafeEqual(expectedBuf, providedBuf)) return null;
  try {
    const claims = JSON.parse(
      Buffer.from(payload, 'base64url').toString('utf8'),
    );
    if (!claims || typeof claims.sub !== 'string' || !claims.sub) return null;
    if (!Number.isFinite(Number(claims.exp)) || Number(claims.exp) <= Date.now()) {
      return null;
    }
    return claims;
  } catch {
    return null;
  }
}

function authenticateRequest(req) {
  const authHeader = String(req.headers.authorization || '').trim();
  if (!authHeader.startsWith('Bearer ')) return null;
  const token = authHeader.slice(7).trim();
  return verifyJwt(token);
}

function issueJwt({ userId, email, displayName }) {
  const now = Date.now();
  const expiresAt = now + TOKEN_TTL_MS;
  const header = base64UrlEncode(JSON.stringify({ alg: 'HS256', typ: 'JWT' }));
  const payload = base64UrlEncode(
    JSON.stringify({
      sub: userId,
      email,
      name: displayName,
      mode: 'local_server',
      iat: now,
      exp: expiresAt,
    }),
  );
  const sig = signHmac(`${header}.${payload}`);
  return { token: `${header}.${payload}.${sig}`, expiresAt };
}

function initDatabase(dbPath) {
  if (dbPath !== ':memory:') {
    fs.mkdirSync(path.dirname(dbPath), { recursive: true });
  }
  const db = new DatabaseSync(dbPath);
  if (dbPath !== ':memory:') {
    db.exec(`
      PRAGMA journal_mode = WAL;
      PRAGMA synchronous = NORMAL;
      PRAGMA temp_store = MEMORY;
      PRAGMA cache_size = -16000;
      PRAGMA mmap_size = 67108864;
    `);
  }
  db.exec(`
    CREATE TABLE IF NOT EXISTS users (
      id TEXT PRIMARY KEY,
      email TEXT NOT NULL UNIQUE,
      password_hash TEXT NOT NULL,
      display_name TEXT NOT NULL,
      created_at INTEGER NOT NULL
    );

    CREATE TABLE IF NOT EXISTS reading_progress (
      user_id TEXT NOT NULL,
      article_id TEXT NOT NULL,
      progress_percent REAL NOT NULL DEFAULT 0,
      scroll_offset REAL NOT NULL DEFAULT 0,
      last_paragraph_index INTEGER NOT NULL DEFAULT 0,
      is_completed INTEGER NOT NULL DEFAULT 0,
      completed_at INTEGER,
      total_read_seconds INTEGER NOT NULL DEFAULT 0,
      version INTEGER NOT NULL DEFAULT 1,
      sync_status TEXT NOT NULL DEFAULT 'synced',
      updated_at INTEGER NOT NULL,
      PRIMARY KEY (user_id, article_id)
    );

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
      sync_status TEXT NOT NULL DEFAULT 'synced',
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL,
      UNIQUE (user_id, word_normalized, article_id)
    );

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
      received_at INTEGER NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_srv_events_name_ts ON analytics_events (event_name, ts DESC);

    CREATE TABLE IF NOT EXISTS ai_cache (
      cache_key TEXT PRIMARY KEY,
      feature TEXT NOT NULL,
      response_json TEXT NOT NULL,
      model TEXT NOT NULL,
      created_at INTEGER NOT NULL
    );
  `);

  // Pre-compile all SQL statements once at startup (eliminates per-request SQL parsing overhead)
  const stmts = {
    countEvents: db.prepare('SELECT COUNT(*) AS cnt FROM analytics_events'),
    findUserByEmail: db.prepare('SELECT * FROM users WHERE email = ?'),
    findUserIdByEmail: db.prepare('SELECT id FROM users WHERE email = ?'),
    insertUser: db.prepare(
      'INSERT INTO users (id, email, password_hash, display_name, created_at) VALUES (?, ?, ?, ?, ?)',
    ),
    getProg: db.prepare(
      'SELECT * FROM reading_progress WHERE user_id = ? AND article_id = ?',
    ),
    upsertProg: db.prepare(`
      INSERT INTO reading_progress (
        user_id, article_id, progress_percent, scroll_offset,
        last_paragraph_index, is_completed, completed_at,
        total_read_seconds, version, sync_status, updated_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(user_id, article_id) DO UPDATE SET
        progress_percent = excluded.progress_percent,
        scroll_offset = excluded.scroll_offset,
        last_paragraph_index = excluded.last_paragraph_index,
        is_completed = excluded.is_completed,
        completed_at = excluded.completed_at,
        total_read_seconds = excluded.total_read_seconds,
        version = excluded.version,
        sync_status = excluded.sync_status,
        updated_at = excluded.updated_at
    `),
    getVocab: db.prepare(
      'SELECT * FROM vocabulary WHERE user_id = ? AND word_normalized = ? AND article_id = ?',
    ),
    upsertVocab: db.prepare(`
      INSERT INTO vocabulary (
        id, user_id, word, word_normalized, phonetic, part_of_speech,
        meaning_zh, meaning_en, example_sentence, article_id,
        paragraph_index, context_sentence, is_deleted, deleted_at,
        version, sync_status, created_at, updated_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(user_id, word_normalized, article_id) DO UPDATE SET
        word = excluded.word,
        phonetic = excluded.phonetic,
        part_of_speech = excluded.part_of_speech,
        meaning_zh = excluded.meaning_zh,
        meaning_en = excluded.meaning_en,
        example_sentence = excluded.example_sentence,
        paragraph_index = excluded.paragraph_index,
        context_sentence = excluded.context_sentence,
        is_deleted = excluded.is_deleted,
        deleted_at = excluded.deleted_at,
        version = excluded.version,
        sync_status = excluded.sync_status,
        updated_at = excluded.updated_at
    `),
    pullProg: db.prepare(
      'SELECT * FROM reading_progress WHERE user_id = ? AND updated_at >= ?',
    ),
    pullVocab: db.prepare(
      'SELECT * FROM vocabulary WHERE user_id = ? AND updated_at >= ?',
    ),
    insertEvent: db.prepare(`
      INSERT OR IGNORE INTO analytics_events (
        event_id, event_name, user_id, device_id, session_id,
        app_version, platform, network_type, ts, payload_json, received_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    `),
    analyticsSummary: db.prepare(
      'SELECT event_name, COUNT(*) AS cnt FROM analytics_events GROUP BY event_name ORDER BY cnt DESC',
    ),
    getAiCache: db.prepare('SELECT * FROM ai_cache WHERE cache_key = ?'),
    upsertAiCache: db.prepare(`
      INSERT INTO ai_cache (cache_key, feature, response_json, model, created_at)
      VALUES (?, ?, ?, ?, ?)
      ON CONFLICT(cache_key) DO UPDATE SET
        response_json = excluded.response_json,
        model = excluded.model,
        created_at = excluded.created_at
    `),
  };

  // Seed default Demo account idempotently
  if (!stmts.findUserIdByEmail.get('reader@lexiread.app')) {
    stmts.insertUser.run(
      'usr_demo_lexiread',
      'reader@lexiread.app',
      hashPassword('Lexi1234!'),
      'Alex Lin',
      Date.now(),
    );
  }

  return { db, stmts };
}

function runInTransaction(db, fn) {
  db.exec('BEGIN IMMEDIATE');
  try {
    const out = fn();
    db.exec('COMMIT');
    return out;
  } catch (err) {
    try {
      db.exec('ROLLBACK');
    } catch (_) {
      // ignore rollback error
    }
    throw err;
  }
}

function mergeProgressRow(existing, incoming) {
  if (!existing) {
    return {
      ...incoming,
      version: Math.max(1, Number(incoming.version || 1)),
      sync_status: 'synced',
      conflict: false,
    };
  }
  const conflict =
    Number(incoming.version || 1) <= Number(existing.version || 1) &&
    Number(incoming.updated_at || 0) !== Number(existing.updated_at || 0);

  const incomingWins =
    Number(incoming.updated_at || 0) >= Number(existing.updated_at || 0);
  const winner = incomingWins ? incoming : existing;
  const completed =
    Number(existing.is_completed || 0) === 1 ||
    Number(incoming.is_completed || 0) === 1;
  const completedAtCandidates = [existing.completed_at, incoming.completed_at]
    .filter((v) => v != null)
    .map(Number);

  return {
    user_id: existing.user_id,
    article_id: existing.article_id,
    progress_percent: completed ? 1.0 : Number(winner.progress_percent || 0),
    scroll_offset: Number(winner.scroll_offset || 0),
    last_paragraph_index: Number(winner.last_paragraph_index || 0),
    is_completed: completed ? 1 : 0,
    completed_at: completed
      ? completedAtCandidates.length > 0
        ? Math.min(...completedAtCandidates)
        : Date.now()
      : null,
    total_read_seconds: Math.max(
      Number(existing.total_read_seconds || 0),
      Number(incoming.total_read_seconds || 0),
    ),
    version:
      Math.max(Number(existing.version || 1), Number(incoming.version || 1)) + 1,
    sync_status: 'synced',
    updated_at: Math.max(
      Number(existing.updated_at || 0),
      Number(incoming.updated_at || 0),
    ),
    conflict,
  };
}

function mergeVocabRow(existing, incoming) {
  if (!existing) {
    return {
      ...incoming,
      version: Math.max(1, Number(incoming.version || 1)),
      sync_status: 'synced',
      conflict: false,
    };
  }
  const conflict =
    Number(incoming.version || 1) <= Number(existing.version || 1) &&
    Number(incoming.updated_at || 0) !== Number(existing.updated_at || 0);

  const incomingWins =
    Number(incoming.updated_at || 0) >= Number(existing.updated_at || 0);
  const winner = incomingWins ? incoming : existing;

  return {
    ...winner,
    id: existing.id,
    version:
      Math.max(Number(existing.version || 1), Number(incoming.version || 1)) + 1,
    sync_status: 'synced',
    created_at: Math.min(
      Number(existing.created_at || Date.now()),
      Number(incoming.created_at || Date.now()),
    ),
    updated_at: Math.max(
      Number(existing.updated_at || 0),
      Number(incoming.updated_at || 0),
    ),
    conflict,
  };
}

function readJsonBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let totalLen = 0;
    req.on('data', (chunk) => {
      totalLen += chunk.length;
      if (totalLen > 2 * 1024 * 1024) {
        reject(new Error('Payload too large'));
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => {
      if (totalLen === 0) return resolve({});
      try {
        resolve(JSON.parse(Buffer.concat(chunks, totalLen).toString('utf8')));
      } catch (err) {
        reject(err);
      }
    });
    req.on('error', reject);
  });
}

function sendJson(res, status, data) {
  const payload = JSON.stringify(data);
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': Buffer.byteLength(payload),
    'Access-Control-Allow-Origin': '*',
    'Access-Control-Allow-Headers': 'Content-Type, Authorization',
    'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
  });
  res.end(payload);
}

const VALID_CEFR_LEVELS = new Set(['A2', 'B1', 'B2', 'C1']);

function extractJsonObject(rawContent) {
  const trimmed = String(rawContent || '').trim();
  const fenced = trimmed.match(/```(?:json)?\s*([\s\S]*?)```/i);
  const candidate = fenced ? fenced[1].trim() : trimmed;
  try {
    return JSON.parse(candidate);
  } catch {
    const start = candidate.indexOf('{');
    const end = candidate.lastIndexOf('}');
    if (start >= 0 && end > start) {
      return JSON.parse(candidate.slice(start, end + 1));
    }
    throw new Error('GLM returned non-JSON content');
  }
}

async function callZhipuGlm({
  apiKey,
  baseUrl,
  model,
  messages,
  temperature = 0.2,
  fetchImpl = globalThis.fetch,
}) {
  const resp = await fetchImpl(baseUrl, {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      Authorization: `Bearer ${apiKey}`,
    },
    body: JSON.stringify({
      model,
      messages,
      temperature,
      response_format: { type: 'json_object' },
    }),
  });
  if (!resp.ok) {
    const errBody = await resp.text();
    throw new Error(`GLM HTTP ${resp.status}: ${errBody.slice(0, 240)}`);
  }
  const body = await resp.json();
  const rawText = body?.choices?.[0]?.message?.content;
  if (!rawText) {
    throw new Error('GLM response missing choices[0].message.content');
  }
  const parsed = extractJsonObject(rawText);
  const totalTokens = Number(body?.usage?.total_tokens || 0);
  return { data: parsed, totalTokens, model: body?.model || model };
}

function sanitizeArticleEnrichment(raw, { paragraphs, baselineCefr, baselineFk }) {
  const maxParaIdx = Math.max(0, paragraphs.length - 1);
  const cefrRaw = String(raw?.cefr_level || baselineCefr || 'B1').toUpperCase();
  const cefrLevel = VALID_CEFR_LEVELS.has(cefrRaw)
    ? cefrRaw
    : VALID_CEFR_LEVELS.has(baselineCefr)
      ? baselineCefr
      : 'B1';

  const takeaways = Array.isArray(raw?.takeaways)
    ? raw.takeaways.map((t) => String(t || '').trim()).filter(Boolean).slice(0, 4)
    : [];

  const rawQuiz = Array.isArray(raw?.quiz) ? raw.quiz : [];
  const quiz = rawQuiz.slice(0, 3).map((q, idx) => {
    const opts = Array.isArray(q?.options)
      ? q.options.map((o) => String(o || '').trim()).filter(Boolean).slice(0, 4)
      : [];
    while (opts.length < 4) opts.push(`Option ${opts.length + 1}`);
    const ans = Math.min(3, Math.max(0, Number(q?.answer_index ?? 0) | 0));
    const para = Math.min(
      maxParaIdx,
      Math.max(0, Number(q?.evidence_paragraph_index ?? idx) | 0),
    );
    return {
      question: String(q?.question || `Question ${idx + 1}`).trim(),
      options: opts,
      answer_index: ans,
      explanation: String(q?.explanation || '请结合对应原文段落理解。').trim(),
      evidence_paragraph_index: para,
      skill_type: String(q?.skill_type || 'comprehension'),
    };
  });

  return {
    summary_zh: String(raw?.summary_zh || '').trim(),
    takeaways,
    cefr_level: cefrLevel,
    cefr_rationale: String(raw?.cefr_rationale || '').trim(),
    flesch_kincaid_grade: Number(baselineFk || 9.0),
    quiz,
  };
}

export function createAppServer({
  dbPath = ':memory:',
  glmApiKey = process.env.ZHIPU_API_KEY || '',
  glmBaseUrl =
    process.env.ZHIPU_BASE_URL ||
    'https://open.bigmodel.cn/api/paas/v4/chat/completions',
  glmModel = process.env.ZHIPU_MODEL || 'glm-4-flash',
  fetchImpl = globalThis.fetch,
} = {}) {
  const { db, stmts } = initDatabase(dbPath);

  const server = http.createServer(async (req, res) => {
    try {
      const url = new URL(req.url || '/', 'http://127.0.0.1');
      if (req.method === 'OPTIONS') {
        res.writeHead(204, {
          'Access-Control-Allow-Origin': '*',
          'Access-Control-Allow-Headers': 'Content-Type, Authorization',
          'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
        });
        return res.end();
      }

      if (req.method === 'GET' && url.pathname === '/api/health') {
        const eventCount = stmts.countEvents.get().cnt;
        return sendJson(res, 200, {
          status: 'ok',
          service: 'lexiread-local-sync',
          events_stored: eventCount,
          ts: Date.now(),
        });
      }

      if (req.method === 'POST' && url.pathname === '/api/auth/register') {
        const body = await readJsonBody(req);
        const email = String(body.email || '').trim().toLowerCase();
        const password = String(body.password || '');
        const displayName =
          String(body.display_name || '').trim() || email.split('@')[0];
        if (!email || password.length < 6) {
          return sendJson(res, 400, { error: 'Invalid email or password' });
        }
        if (stmts.findUserIdByEmail.get(email)) {
          return sendJson(res, 409, { error: 'Email already exists' });
        }
        const id = `usr_${crypto.randomUUID().slice(0, 12)}`;
        const now = Date.now();
        stmts.insertUser.run(id, email, hashPassword(password), displayName, now);
        const jwt = issueJwt({ userId: id, email, displayName });
        return sendJson(res, 201, {
          user: { id, email, display_name: displayName, created_at: now },
          token: jwt.token,
          expires_at: jwt.expiresAt,
        });
      }

      if (req.method === 'POST' && url.pathname === '/api/auth/login') {
        const body = await readJsonBody(req);
        const email = String(body.email || '').trim().toLowerCase();
        const password = String(body.password || '');
        const user = stmts.findUserByEmail.get(email);
        if (!user || user.password_hash !== hashPassword(password)) {
          return sendJson(res, 401, { error: 'Invalid credentials' });
        }
        const jwt = issueJwt({
          userId: user.id,
          email: user.email,
          displayName: user.display_name,
        });
        return sendJson(res, 200, {
          user: {
            id: user.id,
            email: user.email,
            display_name: user.display_name,
            created_at: user.created_at,
          },
          token: jwt.token,
          expires_at: jwt.expiresAt,
        });
      }

      if (req.method === 'POST' && url.pathname === '/api/sync/push') {
        const claims = authenticateRequest(req);
        if (!claims) {
          return sendJson(res, 401, {
            error: 'Unauthorized: valid Bearer JWT required',
          });
        }
        const body = await readJsonBody(req);
        if (body.user_id && String(body.user_id) !== claims.sub) {
          return sendJson(res, 403, {
            error: 'Forbidden: cross-user push rejected',
          });
        }
        const progressList = Array.isArray(body.reading_progress)
          ? body.reading_progress
          : [];
        const vocabList = Array.isArray(body.vocabulary) ? body.vocabulary : [];
        for (const item of progressList) {
          if (item.user_id && String(item.user_id) !== claims.sub) {
            return sendJson(res, 403, {
              error: 'Forbidden: cross-user reading_progress row rejected',
            });
          }
          item.user_id = claims.sub;
        }
        for (const item of vocabList) {
          if (item.user_id && String(item.user_id) !== claims.sub) {
            return sendJson(res, 403, {
              error: 'Forbidden: cross-user vocabulary row rejected',
            });
          }
          item.user_id = claims.sub;
        }

        // Single atomic WAL transaction for all progress + vocabulary upserts
        const conflictsResolved = runInTransaction(db, () => {
          let conflicts = 0;
          for (const item of progressList) {
            const existing = stmts.getProg.get(item.user_id, item.article_id);
            const merged = mergeProgressRow(existing, item);
            if (merged.conflict) conflicts++;
            stmts.upsertProg.run(
              merged.user_id,
              merged.article_id,
              merged.progress_percent,
              merged.scroll_offset,
              merged.last_paragraph_index,
              merged.is_completed,
              merged.completed_at,
              merged.total_read_seconds,
              merged.version,
              'synced',
              merged.updated_at,
            );
          }

          for (const item of vocabList) {
            const existing = stmts.getVocab.get(
              item.user_id,
              item.word_normalized,
              item.article_id,
            );
            const merged = mergeVocabRow(existing, item);
            if (merged.conflict) conflicts++;
            stmts.upsertVocab.run(
              merged.id,
              merged.user_id,
              merged.word,
              merged.word_normalized,
              merged.phonetic || '',
              merged.part_of_speech || 'word',
              merged.meaning_zh || '',
              merged.meaning_en || '',
              merged.example_sentence || '',
              merged.article_id,
              Number(merged.paragraph_index || 0),
              merged.context_sentence || '',
              Number(merged.is_deleted || 0),
              merged.deleted_at ?? null,
              merged.version,
              'synced',
              Number(merged.created_at || Date.now()),
              Number(merged.updated_at || Date.now()),
            );
          }
          return conflicts;
        });

        return sendJson(res, 200, {
          ok: true,
          processed_progress: progressList.length,
          processed_vocabulary: vocabList.length,
          conflicts_resolved: conflictsResolved,
          server_ts: Date.now(),
        });
      }

      if (req.method === 'GET' && url.pathname === '/api/sync/pull') {
        const claims = authenticateRequest(req);
        if (!claims) {
          return sendJson(res, 401, {
            error: 'Unauthorized: valid Bearer JWT required',
          });
        }
        const requestedUserId = url.searchParams.get('user_id') || '';
        if (requestedUserId && requestedUserId !== claims.sub) {
          return sendJson(res, 403, {
            error: 'Forbidden: cross-user pull rejected',
          });
        }
        const userId = requestedUserId || claims.sub;
        const since = Number(url.searchParams.get('since') || 0);
        const readingProgress = stmts.pullProg.all(userId, since);
        const vocabulary = stmts.pullVocab.all(userId, since);
        return sendJson(res, 200, {
          user_id: userId,
          reading_progress: readingProgress,
          vocabulary,
          server_ts: Date.now(),
        });
      }

      if (req.method === 'POST' && url.pathname === '/api/analytics/batch') {
        const body = await readJsonBody(req);
        const events = Array.isArray(body.events) ? body.events : [];
        const now = Date.now();

        // Single atomic WAL transaction collapses N fsyncs into 1 commit (~50x-100x faster)
        const { acceptedIds, duplicateIds } = runInTransaction(db, () => {
          const accepted = [];
          const duplicates = [];
          for (const evt of events) {
            const info = stmts.insertEvent.run(
              String(evt.event_id),
              String(evt.event_name),
              String(evt.user_id || 'anonymous'),
              String(evt.device_id || 'unknown'),
              String(evt.session_id || 'unknown'),
              String(evt.app_version || '1.0.0'),
              String(evt.platform || 'unknown'),
              String(evt.network_type || 'unknown'),
              Number(evt.ts || now),
              JSON.stringify(evt.payload || {}),
              now,
            );
            if (info.changes > 0) {
              accepted.push(evt.event_id);
            } else {
              duplicates.push(evt.event_id);
            }
          }
          return { acceptedIds: accepted, duplicateIds: duplicates };
        });

        return sendJson(res, 200, {
          ok: true,
          accepted: acceptedIds.length,
          duplicates: duplicateIds.length,
          accepted_ids: acceptedIds,
          duplicate_ids: duplicateIds,
        });
      }

      if (req.method === 'GET' && url.pathname === '/api/analytics/summary') {
        const counts = stmts.analyticsSummary.all();
        return sendJson(res, 200, { events_by_name: counts });
      }

      if (req.method === 'GET' && url.pathname === '/api/ai/status') {
        return sendJson(res, 200, {
          provider: 'zhipu_glm',
          configured: Boolean(glmApiKey),
          model: glmModel,
          endpoint: glmBaseUrl,
        });
      }

      if (req.method === 'POST' && url.pathname === '/api/ai/word-explain') {
        const claims = authenticateRequest(req);
        if (!claims) {
          return sendJson(res, 401, {
            error: 'Unauthorized: valid Bearer JWT required',
          });
        }
        const body = await readJsonBody(req);
        const word = String(body.word || '').trim();
        const contextSentence = String(body.context_sentence || '').trim();
        const articleTitle = String(body.article_title || '').trim();
        if (!word) {
          return sendJson(res, 400, { error: 'Missing word' });
        }

        const cacheKey = crypto
          .createHash('sha256')
          .update(`word::${word.toLowerCase()}::${contextSentence}`)
          .digest('hex');
        const cached = stmts.getAiCache.get(cacheKey);
        if (cached && !body.force_refresh) {
          return sendJson(res, 200, {
            ok: true,
            provider: 'zhipu_glm',
            model: cached.model,
            cache_hit: true,
            total_tokens: 0,
            data: JSON.parse(cached.response_json),
          });
        }

        if (!glmApiKey) {
          return sendJson(res, 503, {
            error: 'ZHIPU_API_KEY not configured on server',
            fallback_recommended: true,
          });
        }

        const { data, totalTokens, model } = await callZhipuGlm({
          apiKey: glmApiKey,
          baseUrl: glmBaseUrl,
          model: glmModel,
          temperature: 0.2,
          fetchImpl,
          messages: [
            {
              role: 'system',
              content:
                'You are an expert bilingual English reading tutor. Return strictly valid JSON with keys: "contextual_meaning_zh" (concise Chinese meaning in this exact sentence), "contextual_meaning_en" (short English definition), "grammar_note" (1 sentence in Chinese on role/usage in this sentence), "collocations" (array of 2-3 natural English phrases), "memory_tip" (1 concise Chinese mnemonic or distinction tip).',
            },
            {
              role: 'user',
              content: `Word: "${word}"\nArticle: "${articleTitle}"\nSentence: "${contextSentence}"`,
            },
          ],
        });

        const normalized = {
          contextual_meaning_zh: String(data.contextual_meaning_zh || '').trim(),
          contextual_meaning_en: String(data.contextual_meaning_en || '').trim(),
          grammar_note: String(data.grammar_note || '').trim(),
          collocations: Array.isArray(data.collocations)
            ? data.collocations.map((c) => String(c).trim()).filter(Boolean).slice(0, 3)
            : [],
          memory_tip: String(data.memory_tip || '').trim(),
        };
        stmts.upsertAiCache.run(
          cacheKey,
          'word_explain',
          JSON.stringify(normalized),
          model,
          Date.now(),
        );
        return sendJson(res, 200, {
          ok: true,
          provider: 'zhipu_glm',
          model,
          cache_hit: false,
          total_tokens: totalTokens,
          data: normalized,
        });
      }

      if (req.method === 'POST' && url.pathname === '/api/ai/analyze-article') {
        const claims = authenticateRequest(req);
        if (!claims) {
          return sendJson(res, 401, {
            error: 'Unauthorized: valid Bearer JWT required',
          });
        }
        const body = await readJsonBody(req);
        const articleId = String(body.article_id || 'custom').trim();
        const title = String(body.title || '').trim();
        const paragraphs = Array.isArray(body.paragraphs)
          ? body.paragraphs.map((p) => String(p || '').trim()).filter(Boolean)
          : [];
        const baselineCefr = String(body.baseline_cefr || 'B1').toUpperCase();
        const baselineFk = Number(body.baseline_fk_grade || 9.0);
        if (paragraphs.length === 0) {
          return sendJson(res, 400, { error: 'Missing article paragraphs' });
        }

        const textFingerprint = crypto
          .createHash('sha256')
          .update(`article::${articleId}::${paragraphs.join('\n')}`)
          .digest('hex');
        const cached = stmts.getAiCache.get(textFingerprint);
        if (cached && !body.force_refresh) {
          return sendJson(res, 200, {
            ok: true,
            provider: 'zhipu_glm',
            model: cached.model,
            cache_hit: true,
            total_tokens: 0,
            data: JSON.parse(cached.response_json),
          });
        }

        if (!glmApiKey) {
          return sendJson(res, 503, {
            error: 'ZHIPU_API_KEY not configured on server',
            fallback_recommended: true,
          });
        }

        const indexedBody = paragraphs
          .map((p, idx) => `[Paragraph ${idx}] ${p}`)
          .join('\n\n')
          .slice(0, 6500);

        const { data, totalTokens, model } = await callZhipuGlm({
          apiKey: glmApiKey,
          baseUrl: glmBaseUrl,
          model: glmModel,
          temperature: 0.25,
          fetchImpl,
          messages: [
            {
              role: 'system',
              content:
                'You are an English reading curriculum designer. Analyze the numbered paragraphs and return strictly valid JSON with keys: "summary_zh" (2-sentence Chinese executive summary), "takeaways" (array of 3 concise Chinese+English bullet points), "cefr_level" (one of "A2","B1","B2","C1", anchored around the provided readability baseline), "cefr_rationale" (1 sentence in Chinese explaining lexical/syntactic difficulty), and "quiz" (array of exactly 3 multiple-choice English comprehension questions: 1 main_idea, 1 detail, 1 vocab; each item has "question", "options" [4 strings], "answer_index" [0-3], "explanation" [Chinese], "evidence_paragraph_index" [integer paragraph index], "skill_type").',
            },
            {
              role: 'user',
              content: `Title: ${title}\nBaseline Readability: FK=${baselineFk}, Suggested CEFR=${baselineCefr}\n\n${indexedBody}`,
            },
          ],
        });

        const sanitized = sanitizeArticleEnrichment(data, {
          paragraphs,
          baselineCefr,
          baselineFk,
        });
        stmts.upsertAiCache.run(
          textFingerprint,
          'analyze_article',
          JSON.stringify(sanitized),
          model,
          Date.now(),
        );
        return sendJson(res, 200, {
          ok: true,
          provider: 'zhipu_glm',
          model,
          cache_hit: false,
          total_tokens: totalTokens,
          data: sanitized,
        });
      }

      if (req.method === 'POST' && url.pathname === '/api/ai/translate-paragraph') {
        const claims = authenticateRequest(req);
        if (!claims) {
          return sendJson(res, 401, {
            error: 'Unauthorized: valid Bearer JWT required',
          });
        }
        const body = await readJsonBody(req);
        const articleId = String(body.article_id || 'custom').trim();
        const articleTitle = String(body.article_title || '').trim();
        const paragraphIndex = Number(body.paragraph_index ?? 0);
        const paragraph = String(body.paragraph || '').trim();
        if (!paragraph) {
          return sendJson(res, 400, { error: 'Missing paragraph text' });
        }

        const cacheKey = crypto
          .createHash('sha256')
          .update(`para::${articleId}::${paragraphIndex}::${paragraph}`)
          .digest('hex');
        const cached = stmts.getAiCache.get(cacheKey);
        if (cached && !body.force_refresh) {
          return sendJson(res, 200, {
            ok: true,
            provider: 'zhipu_glm',
            model: cached.model,
            cache_hit: true,
            total_tokens: 0,
            data: JSON.parse(cached.response_json),
          });
        }

        if (!glmApiKey) {
          return sendJson(res, 503, {
            error: 'ZHIPU_API_KEY not configured on server',
            fallback_recommended: true,
          });
        }

        const { data, totalTokens, model } = await callZhipuGlm({
          apiKey: glmApiKey,
          baseUrl: glmBaseUrl,
          model: glmModel,
          temperature: 0.2,
          fetchImpl,
          messages: [
            {
              role: 'system',
              content:
                'You are an expert English-to-Chinese literary and technical translator. Return strictly valid JSON with key "translation_zh" containing a natural, accurate Simplified Chinese translation of the given English paragraph.',
            },
            {
              role: 'user',
              content: `Article: "${articleTitle}"\nParagraph: ${paragraph}`,
            },
          ],
        });

        const normalized = {
          translation_zh: String(data.translation_zh || '').trim(),
        };
        stmts.upsertAiCache.run(
          cacheKey,
          'translate_paragraph',
          JSON.stringify(normalized),
          model,
          Date.now(),
        );
        return sendJson(res, 200, {
          ok: true,
          provider: 'zhipu_glm',
          model,
          cache_hit: false,
          total_tokens: totalTokens,
          data: normalized,
        });
      }

      return sendJson(res, 404, { error: 'Not Found' });
    } catch (err) {
      return sendJson(res, 500, { error: err.message });
    }
  });

  return { server, db };
}

const isDirectRun =
  process.argv[1] &&
  path.resolve(process.argv[1]) === path.resolve(fileURLToPath(import.meta.url));

if (isDirectRun) {
  const port = Number(process.env.PORT || 8787);
  const dbPath =
    process.env.DB_PATH ||
    path.resolve(
      path.dirname(fileURLToPath(import.meta.url)),
      '../data/lexiread_server.db',
    );
  const { server } = createAppServer({ dbPath });
  server.listen(port, '127.0.0.1', () => {
    console.log(
      `[LexiRead Sync Server] listening on http://127.0.0.1:${port} (SQLite: ${dbPath})`,
    );
  });
}
