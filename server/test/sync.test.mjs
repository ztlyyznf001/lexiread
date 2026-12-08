import test from 'node:test';
import assert from 'node:assert/strict';
import { createAppServer } from '../src/index.mjs';

async function startTestServer(opts = {}) {
  const { server, db } = createAppServer({ dbPath: ':memory:', ...opts });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();
  const baseUrl = `http://127.0.0.1:${port}`;
  return {
    baseUrl,
    close: () =>
      new Promise((resolve) => {
        server.close(() => {
          db.close();
          resolve();
        });
      }),
  };
}

test('Auth register & login returns signed JWT token', async () => {
  const srv = await startTestServer();
  try {
    const reg = await fetch(`${srv.baseUrl}/api/auth/register`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        email: 'analyst@lexiread.app',
        password: 'password123',
        display_name: 'Data Analyst',
      }),
    });
    assert.equal(reg.status, 201);
    const regBody = await reg.json();
    assert.equal(regBody.user.email, 'analyst@lexiread.app');
    assert.equal(regBody.token.split('.').length, 3);

    const login = await fetch(`${srv.baseUrl}/api/auth/login`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        email: 'analyst@lexiread.app',
        password: 'password123',
      }),
    });
    assert.equal(login.status, 200);
    const loginBody = await login.json();
    assert.equal(loginBody.user.id, regBody.user.id);
  } finally {
    await srv.close();
  }
});

test('Sync push resolves reading_progress & vocabulary conflicts deterministically', async () => {
  const srv = await startTestServer();
  try {
    const login = await fetch(`${srv.baseUrl}/api/auth/login`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        email: 'reader@lexiread.app',
        password: 'Lexi1234!',
      }),
    });
    assert.equal(login.status, 200);
    const { token } = await login.json();
    const authHeaders = {
      'Content-Type': 'application/json',
      Authorization: `Bearer ${token}`,
    };

    // Device A pushes completed article with 300s read time
    const pushA = await fetch(`${srv.baseUrl}/api/sync/push`, {
      method: 'POST',
      headers: authHeaders,
      body: JSON.stringify({
        user_id: 'usr_demo_lexiread',
        reading_progress: [
          {
            user_id: 'usr_demo_lexiread',
            article_id: 'art_tech_01',
            progress_percent: 1.0,
            scroll_offset: 900,
            last_paragraph_index: 5,
            is_completed: 1,
            completed_at: 1700000100000,
            total_read_seconds: 300,
            version: 2,
            updated_at: 1700000100000,
          },
        ],
        vocabulary: [
          {
            id: 'voc_1',
            user_id: 'usr_demo_lexiread',
            word: 'pragmatic',
            word_normalized: 'pragmatic',
            phonetic: '/p/',
            part_of_speech: 'adj.',
            meaning_zh: '务实的',
            meaning_en: 'practical',
            example_sentence: 'example',
            article_id: 'art_tech_01',
            paragraph_index: 1,
            context_sentence: 'ctx',
            is_deleted: 0,
            version: 1,
            created_at: 1700000000000,
            updated_at: 1700000050000,
          },
        ],
      }),
    });
    assert.equal(pushA.status, 200);

    // Device B (offline stale version 1, newer updated_at) pushes incomplete progress (180s)
    // and soft-deletes 'pragmatic' with newer updated_at
    const pushB = await fetch(`${srv.baseUrl}/api/sync/push`, {
      method: 'POST',
      headers: authHeaders,
      body: JSON.stringify({
        user_id: 'usr_demo_lexiread',
        reading_progress: [
          {
            user_id: 'usr_demo_lexiread',
            article_id: 'art_tech_01',
            progress_percent: 0.4,
            scroll_offset: 320,
            last_paragraph_index: 2,
            is_completed: 0,
            completed_at: null,
            total_read_seconds: 180,
            version: 1,
            updated_at: 1700000200000,
          },
        ],
        vocabulary: [
          {
            id: 'voc_1',
            user_id: 'usr_demo_lexiread',
            word: 'pragmatic',
            word_normalized: 'pragmatic',
            phonetic: '/p/',
            part_of_speech: 'adj.',
            meaning_zh: '务实的',
            meaning_en: 'practical',
            example_sentence: 'example',
            article_id: 'art_tech_01',
            paragraph_index: 1,
            context_sentence: 'ctx',
            is_deleted: 1,
            deleted_at: 1700000200000,
            version: 1,
            created_at: 1700000000000,
            updated_at: 1700000200000,
          },
        ],
      }),
    });
    const pushBBody = await pushB.json();
    assert.equal(pushB.status, 200);
    assert.equal(pushBBody.conflicts_resolved, 2);

    const pull = await fetch(
      `${srv.baseUrl}/api/sync/pull?user_id=usr_demo_lexiread&since=0`,
      { headers: authHeaders },
    );
    assert.equal(pull.status, 200);
    const pullBody = await pull.json();
    const prog = pullBody.reading_progress[0];
    // Hybrid merge: completion stays true, total_read_seconds never regresses (max 300), version bumped to 3
    assert.equal(prog.is_completed, 1);
    assert.equal(prog.total_read_seconds, 300);
    assert.equal(prog.progress_percent, 1.0);
    assert.equal(prog.version, 3);

    // Tombstone LWW wins because Device B had newer updated_at
    const vocab = pullBody.vocabulary[0];
    assert.equal(vocab.is_deleted, 1);
    assert.equal(vocab.version, 2);

    // Incremental `since` cursor returns empty delta once caught up
    const pullDelta = await fetch(
      `${srv.baseUrl}/api/sync/pull?user_id=usr_demo_lexiread&since=${pullBody.server_ts}`,
      { headers: authHeaders },
    );
    assert.equal(pullDelta.status, 200);
    const deltaBody = await pullDelta.json();
    assert.equal(deltaBody.reading_progress.length, 0);
    assert.equal(deltaBody.vocabulary.length, 0);
  } finally {
    await srv.close();
  }
});

test('Sync endpoints enforce Bearer JWT auth (401) and anti-IDOR user isolation (403)', async () => {
  const srv = await startTestServer();
  try {
    // Missing token -> 401
    const noAuthPush = await fetch(`${srv.baseUrl}/api/sync/push`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ user_id: 'usr_demo_lexiread' }),
    });
    assert.equal(noAuthPush.status, 401);

    const noAuthPull = await fetch(
      `${srv.baseUrl}/api/sync/pull?user_id=usr_demo_lexiread`,
    );
    assert.equal(noAuthPull.status, 401);

    // Tampered token -> 401
    const badAuthPull = await fetch(
      `${srv.baseUrl}/api/sync/pull?user_id=usr_demo_lexiread`,
      { headers: { Authorization: 'Bearer a.b.tampered' } },
    );
    assert.equal(badAuthPull.status, 401);

    // Valid token for demo user attempting cross-user push/pull -> 403
    const login = await fetch(`${srv.baseUrl}/api/auth/login`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        email: 'reader@lexiread.app',
        password: 'Lexi1234!',
      }),
    });
    const { token } = await login.json();

    const idorPull = await fetch(
      `${srv.baseUrl}/api/sync/pull?user_id=usr_victim_other`,
      { headers: { Authorization: `Bearer ${token}` } },
    );
    assert.equal(idorPull.status, 403);

    const idorPush = await fetch(`${srv.baseUrl}/api/sync/push`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        Authorization: `Bearer ${token}`,
      },
      body: JSON.stringify({
        user_id: 'usr_demo_lexiread',
        reading_progress: [
          {
            user_id: 'usr_victim_other',
            article_id: 'art_tech_01',
            progress_percent: 0.9,
          },
        ],
      }),
    });
    assert.equal(idorPush.status, 403);
  } finally {
    await srv.close();
  }
});

test('Analytics batch endpoint enforces strict event_id idempotency', async () => {
  const srv = await startTestServer();
  try {
    const batch = {
      events: [
        {
          event_id: 'evt_dedup_001',
          event_name: 'article_open',
          user_id: 'u1',
          device_id: 'd1',
          session_id: 's1',
          app_version: '1.0.0',
          platform: 'ios',
          network_type: 'wifi',
          ts: Date.now(),
          payload: { article_id: 'art_tech_01' },
        },
        {
          event_id: 'evt_dedup_002',
          event_name: 'read_duration',
          user_id: 'u1',
          device_id: 'd1',
          session_id: 's1',
          app_version: '1.0.0',
          platform: 'ios',
          network_type: 'wifi',
          ts: Date.now(),
          payload: { article_id: 'art_tech_01', duration_ms: 15000 },
        },
      ],
    };

    const r1 = await fetch(`${srv.baseUrl}/api/analytics/batch`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(batch),
    });
    const b1 = await r1.json();
    assert.equal(b1.accepted, 2);
    assert.equal(b1.duplicates, 0);

    // Re-send exact same batch (simulating client retry after dropped ACK)
    const r2 = await fetch(`${srv.baseUrl}/api/analytics/batch`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(batch),
    });
    const b2 = await r2.json();
    assert.equal(b2.accepted, 0);
    assert.equal(b2.duplicates, 2);
  } finally {
    await srv.close();
  }
});

test('GLM AI BFF endpoints enforce JWT auth, validate JSON & serve SQLite cache', async () => {
  let upstreamCalls = 0;
  let capturedAuth = '';
  const mockGlmFetch = async (_url, init) => {
    upstreamCalls++;
    capturedAuth = init.headers.Authorization;
    const reqBody = JSON.parse(init.body);
    assert.equal(reqBody.response_format.type, 'json_object');
    const isWord = reqBody.messages[1].content.startsWith('Word:');
    const isPara = reqBody.messages[1].content.startsWith('Article:');
    const content = isWord
      ? JSON.stringify({
          contextual_meaning_zh: '在离线架构语境下指“务实可落地的”',
          contextual_meaning_en: 'sensible and practical in real engineering trade-offs',
          grammar_note: '形容词作定语，修饰 alternative。',
          collocations: ['pragmatic alternative', 'pragmatic approach'],
          memory_tip: '联想 practice（实践），强调以实用为导向。',
        })
      : isPara
        ? JSON.stringify({
            translation_zh: '本地优先架构让移动端在离线时也能毫秒级响应。',
          })
        : JSON.stringify({
          summary_zh: '本文介绍本地优先架构在移动端的落地实践。',
          takeaways: ['本地 SQLite 保障零等待响应', '冲突合并保证离线安全', '埋点闭环量化体验'],
          cefr_level: 'B2',
          cefr_rationale: '句式包含复合从句与架构术语，契合 B2 中高级水平。',
          quiz: [
            {
              question: 'What is the main advantage of local-first apps?',
              options: ['Zero latency offline reads', 'No storage needed', 'Only works on Wi-Fi', 'Removes UI animations'],
              answer_index: 0,
              explanation: '首段强调本地优先可实现毫秒级离线读写。',
              evidence_paragraph_index: 99, // out-of-range on purpose to verify sanitization clamp
              skill_type: 'main_idea',
            },
          ],
        });
    return {
      ok: true,
      status: 200,
      json: async () => ({
        model: 'glm-4-flash',
        usage: { total_tokens: 210 },
        choices: [{ message: { content } }],
      }),
    };
  };

  // 1. Without API key -> status reports configured:false & endpoint returns 503 fallback hint
  const noKeySrv = await startTestServer({ glmApiKey: '' });
  try {
    const statusResp = await fetch(`${noKeySrv.baseUrl}/api/ai/status`);
    const statusJson = await statusResp.json();
    assert.equal(statusJson.configured, false);

    const login = await fetch(`${noKeySrv.baseUrl}/api/auth/login`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ email: 'reader@lexiread.app', password: 'Lexi1234!' }),
    });
    const { token } = await login.json();

    const unauth = await fetch(`${noKeySrv.baseUrl}/api/ai/word-explain`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ word: 'pragmatic' }),
    });
    assert.equal(unauth.status, 401);

    const noKeyResp = await fetch(`${noKeySrv.baseUrl}/api/ai/word-explain`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` },
      body: JSON.stringify({ word: 'pragmatic', context_sentence: 'A pragmatic choice.' }),
    });
    assert.equal(noKeyResp.status, 503);
    const noKeyBody = await noKeyResp.json();
    assert.equal(noKeyBody.fallback_recommended, true);
  } finally {
    await noKeySrv.close();
  }

  // 2. With GLM API key -> proxies to GLM, validates & caches in SQLite
  const srv = await startTestServer({
    glmApiKey: 'zhipu_test_secret_key',
    glmModel: 'glm-4-flash',
    fetchImpl: mockGlmFetch,
  });
  try {
    const login = await fetch(`${srv.baseUrl}/api/auth/login`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ email: 'reader@lexiread.app', password: 'Lexi1234!' }),
    });
    const { token } = await login.json();
    const headers = {
      'Content-Type': 'application/json',
      Authorization: `Bearer ${token}`,
    };

    const w1 = await fetch(`${srv.baseUrl}/api/ai/word-explain`, {
      method: 'POST',
      headers,
      body: JSON.stringify({ word: 'pragmatic', context_sentence: 'A pragmatic choice.' }),
    });
    assert.equal(w1.status, 200);
    const wb1 = await w1.json();
    assert.equal(wb1.cache_hit, false);
    assert.equal(wb1.total_tokens, 210);
    assert.equal(capturedAuth, 'Bearer zhipu_test_secret_key');

    // Second identical lookup serves from SQLite cache with 0 upstream calls
    const w2 = await fetch(`${srv.baseUrl}/api/ai/word-explain`, {
      method: 'POST',
      headers,
      body: JSON.stringify({ word: 'pragmatic', context_sentence: 'A pragmatic choice.' }),
    });
    const wb2 = await w2.json();
    assert.equal(wb2.cache_hit, true);
    assert.equal(upstreamCalls, 1);

    // Article analysis clamps out-of-range evidence_paragraph_index safely to paragraphs.length - 1 (1)
    const a1 = await fetch(`${srv.baseUrl}/api/ai/analyze-article`, {
      method: 'POST',
      headers,
      body: JSON.stringify({
        article_id: 'art_custom_01',
        title: 'Local-First Mobile Engineering',
        paragraphs: ['Paragraph zero.', 'Paragraph one.'],
        baseline_cefr: 'B2',
        baseline_fk_grade: 10.4,
      }),
    });
    assert.equal(a1.status, 200);
    const ab1 = await a1.json();
    assert.equal(ab1.data.cefr_level, 'B2');
    assert.equal(ab1.data.quiz[0].evidence_paragraph_index, 1);

    // Paragraph translation proxies to GLM and caches repeat calls
    const p1 = await fetch(`${srv.baseUrl}/api/ai/translate-paragraph`, {
      method: 'POST',
      headers,
      body: JSON.stringify({
        article_id: 'art_custom_01',
        article_title: 'Local-First Mobile Engineering',
        paragraph_index: 0,
        paragraph: 'Local-first software keeps reads instantaneous offline.',
      }),
    });
    assert.equal(p1.status, 200);
    const pb1 = await p1.json();
    assert.equal(pb1.cache_hit, false);
    assert.ok(pb1.data.translation_zh.includes('本地优先'));

    const callsBeforeRepeat = upstreamCalls;
    const p2 = await fetch(`${srv.baseUrl}/api/ai/translate-paragraph`, {
      method: 'POST',
      headers,
      body: JSON.stringify({
        article_id: 'art_custom_01',
        article_title: 'Local-First Mobile Engineering',
        paragraph_index: 0,
        paragraph: 'Local-first software keeps reads instantaneous offline.',
      }),
    });
    assert.equal(p2.status, 200);
    const pb2 = await p2.json();
    assert.equal(pb2.cache_hit, true);
    assert.equal(upstreamCalls, callsBeforeRepeat);
  } finally {
    await srv.close();
  }
});
