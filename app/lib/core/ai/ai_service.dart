import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:sqflite/sqflite.dart';

import '../../features/vocabulary/dictionary_service.dart';
import '../analytics/analytics_schema.dart';
import '../analytics/analytics_service.dart';
import '../db/app_database.dart';
import '../db/models.dart';
import '../network/network_state.dart';
import 'ai_models.dart';
import 'glm_key_store.dart';
import 'readability_grader.dart';

/// Offline-first Dual-Channel Zhipu GLM AI Assistant Service.
///
/// Routing order:
/// 1. Local SQLite v4 cache (`ai_word_cache` / `article_ai_enrichments`) -> 0ms hit.
/// 2. Node.js BFF proxy (`POST /api/ai/*` with Bearer JWT & server `ZHIPU_API_KEY`)
///    when online + `localServer` mode is active.
/// 3. Direct Zhipu GLM OpenAI-compatible API (`open.bigmodel.cn/api/paas/v4/chat/completions`)
///    when online + user configured a personal test API key in native Keychain.
/// 4. Deterministic 0ms offline fallback ([OfflineAiFallbackGenerator] + [ReadabilityGrader])
///    so airplane mode or zero-key evaluations work seamlessly with zero errors.
class AiAssistantService extends ChangeNotifier {
  AiAssistantService({
    required AppDatabase db,
    required GlmKeyStore keyStore,
    required NetworkConfigState Function() readNetwork,
    required String? Function() readJwt,
    required AnalyticsService analytics,
    http.Client? httpClient,
  }) : _db = db,
       _keyStore = keyStore,
       _readNetwork = readNetwork,
       _readJwt = readJwt,
       _analytics = analytics,
       _http = httpClient ?? http.Client();

  final AppDatabase _db;
  final GlmKeyStore _keyStore;
  final NetworkConfigState Function() _readNetwork;
  final String? Function() _readJwt;
  final AnalyticsService _analytics;
  final http.Client _http;

  String? _cachedDirectKey;
  bool _keyLoaded = false;

  GlmKeyStore get keyStore => _keyStore;
  String get activeModel => _keyStore.model;
  String get activeBaseUrl => _keyStore.baseUrl;
  bool get hasDirectKey =>
      _cachedDirectKey != null && _cachedDirectKey!.isNotEmpty;
  String get maskedDirectKey => GlmKeyStore.maskKey(_cachedDirectKey);

  String get activeChannelSummary {
    final net = _readNetwork();
    if (net.isOffline) return '离线模式（本地缓存 + 确定性规则兜底）';
    if (net.transportMode == SyncTransportMode.localServer) {
      return hasDirectKey
          ? 'Node GLM 代理优先（Keychain 直连备选 · $activeModel）'
          : 'Node 后端 GLM 代理（环境变量 ZHIPU_API_KEY）';
    }
    if (hasDirectKey) {
      return 'GLM 直连模式（Keychain 凭据 · $activeModel）';
    }
    return '离线/无 Key 确定性兜底（可在下方填入个人 GLM Key 启用真实模型）';
  }

  Future<void> refreshConfig() async {
    _cachedDirectKey = await _keyStore.readApiKey();
    _keyLoaded = true;
    notifyListeners();
  }

  Future<void> saveDirectApiKey(String key) async {
    await _keyStore.saveApiKey(key);
    _cachedDirectKey = await _keyStore.readApiKey();
    _keyLoaded = true;
    notifyListeners();
  }

  Future<void> clearDirectApiKey() async {
    await _keyStore.clearApiKey();
    _cachedDirectKey = null;
    _keyLoaded = true;
    notifyListeners();
  }

  Future<void> setModel(String model) async {
    await _keyStore.setModel(model);
    notifyListeners();
  }

  Future<void> setBaseUrl(String baseUrl) async {
    await _keyStore.setBaseUrl(baseUrl);
    notifyListeners();
  }

  Future<String?> _ensureDirectKey() async {
    if (!_keyLoaded) {
      _cachedDirectKey = await _keyStore.readApiKey();
      _keyLoaded = true;
    }
    return _cachedDirectKey;
  }

  String _contextHash(String sentence) {
    return sha256
        .convert(utf8.encode(sentence.trim().toLowerCase()))
        .toString()
        .substring(0, 16);
  }

  /// Generates or loads cached contextual word explanation for [rawWord] in [contextSentence].
  Future<AiWordExplanation> explainWordInContext({
    required String rawWord,
    required String contextSentence,
    required String articleId,
    required String articleTitle,
    required DictionaryLookupResult localLookup,
    bool forceRefresh = false,
  }) async {
    final sw = Stopwatch()..start();
    final normalized = DictionaryService.normalizeWord(rawWord);
    final ctxHash = _contextHash(contextSentence);
    final db = await _db.database;

    if (!forceRefresh) {
      final rows = await db.query(
        'ai_word_cache',
        where: 'word_normalized = ? AND context_hash = ?',
        whereArgs: [normalized, ctxHash],
        limit: 1,
      );
      if (rows.isNotEmpty) {
        sw.stop();
        final cached = AiWordExplanation.fromDb(
          rows.first,
        ).copyWith(fromCache: true, latencyMs: sw.elapsedMilliseconds);
        _trackInference(
          feature: 'word_explain',
          model: cached.model,
          source: cached.source.wireName,
          cacheHit: true,
          latencyMs: sw.elapsedMilliseconds,
          totalTokens: 0,
          fallbackUsed: cached.source == AiProviderSource.offlineRule,
          articleId: articleId,
        );
        return cached;
      }
    }

    final net = _readNetwork();
    AiWordExplanation? generated;

    if (!net.isOffline) {
      // Channel 1: Node.js BFF Proxy (server-side ZHIPU_API_KEY)
      if (net.transportMode == SyncTransportMode.localServer) {
        generated = await _tryServerWordExplain(
          baseUrl: net.serverBaseUrl,
          rawWord: rawWord,
          contextSentence: contextSentence,
          articleTitle: articleTitle,
          forceRefresh: forceRefresh,
        );
      }

      // Channel 2: Direct Zhipu GLM API via native Keychain personal key
      if (generated == null) {
        final directKey = await _ensureDirectKey();
        if (directKey != null && directKey.isNotEmpty) {
          generated = await _tryDirectGlmWordExplain(
            apiKey: directKey,
            rawWord: rawWord,
            contextSentence: contextSentence,
            articleTitle: articleTitle,
          );
        }
      }
    }

    // Channel 3: Deterministic offline fallback (never fails)
    final result =
        generated ??
        OfflineAiFallbackGenerator.explainWord(
          rawWord: rawWord,
          contextSentence: contextSentence,
          localLookup: localLookup,
        );

    sw.stop();
    final withLatency = result.copyWith(latencyMs: sw.elapsedMilliseconds);

    // Persist real GLM outputs to SQLite so repeat lookups are 0ms offline;
    // avoid overwriting a real GLM row with an offline fallback.
    if (withLatency.source != AiProviderSource.offlineRule) {
      await db.insert(
        'ai_word_cache',
        withLatency.toDb(
          wordNormalized: normalized,
          contextHash: ctxHash,
          contextSentence: contextSentence,
        ),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      _db.bumpRevision();
    }

    _trackInference(
      feature: 'word_explain',
      model: withLatency.model,
      source: withLatency.source.wireName,
      cacheHit: false,
      latencyMs: sw.elapsedMilliseconds,
      totalTokens: withLatency.totalTokens,
      fallbackUsed: withLatency.source == AiProviderSource.offlineRule,
      articleId: articleId,
    );
    return withLatency;
  }

  /// Loads cached or generates full article AI enrichment:
  /// bilingual summary, 3 takeaways, hybrid CEFR difficulty grading & 3 evidence-linked quiz items.
  Future<ArticleAiEnrichment> enrichArticle({
    required Article article,
    bool forceRefresh = false,
  }) async {
    final sw = Stopwatch()..start();
    final db = await _db.database;
    final maxParaIdx = article.paragraphs.isEmpty
        ? 0
        : article.paragraphs.length - 1;

    if (!forceRefresh) {
      final rows = await db.query(
        'article_ai_enrichments',
        where: 'article_id = ?',
        whereArgs: [article.id],
        limit: 1,
      );
      if (rows.isNotEmpty) {
        sw.stop();
        final cached = ArticleAiEnrichment.fromDb(
          rows.first,
          maxParagraphIndex: maxParaIdx,
        ).copyWith(fromCache: true, latencyMs: sw.elapsedMilliseconds);
        _trackInference(
          feature: 'article_enrich',
          model: cached.model,
          source: cached.source.wireName,
          cacheHit: true,
          latencyMs: sw.elapsedMilliseconds,
          totalTokens: 0,
          fallbackUsed: cached.source == AiProviderSource.offlineRule,
          articleId: article.id,
        );
        return cached;
      }
    }

    final baseline = ReadabilityGrader.analyze(article.paragraphs);
    final net = _readNetwork();
    ArticleAiEnrichment? generated;

    if (!net.isOffline) {
      if (net.transportMode == SyncTransportMode.localServer) {
        generated = await _tryServerAnalyzeArticle(
          baseUrl: net.serverBaseUrl,
          article: article,
          baseline: baseline,
          forceRefresh: forceRefresh,
        );
      }
      if (generated == null) {
        final directKey = await _ensureDirectKey();
        if (directKey != null && directKey.isNotEmpty) {
          generated = await _tryDirectGlmAnalyzeArticle(
            apiKey: directKey,
            article: article,
            baseline: baseline,
          );
        }
      }
    }

    final result =
        generated ??
        OfflineAiFallbackGenerator.enrichArticle(
          articleId: article.id,
          title: article.title,
          summary: article.summary,
          paragraphs: article.paragraphs,
        );

    sw.stop();
    final withLatency = result.copyWith(latencyMs: sw.elapsedMilliseconds);

    // Persist enrichment in SQLite (always persist if GLM succeeded or if no row existed yet)
    if (withLatency.source != AiProviderSource.offlineRule || !forceRefresh) {
      await db.insert(
        'article_ai_enrichments',
        withLatency.toDb(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      _db.bumpRevision();
    }

    _trackInference(
      feature: 'article_enrich',
      model: withLatency.model,
      source: withLatency.source.wireName,
      cacheHit: false,
      latencyMs: sw.elapsedMilliseconds,
      totalTokens: withLatency.totalTokens,
      fallbackUsed: withLatency.source == AiProviderSource.offlineRule,
      articleId: article.id,
    );
    return withLatency;
  }

  /// Translates a single paragraph into natural Chinese with SQLite v5 caching,
  /// Node GLM BFF proxy, Direct GLM fallback, and 0ms offline bilingual gloss fallback.
  Future<AiParagraphTranslation> translateParagraph({
    required Article article,
    required int paragraphIndex,
    required DictionaryService dictionary,
    bool forceRefresh = false,
  }) async {
    final sw = Stopwatch()..start();
    final paragraph =
        paragraphIndex >= 0 && paragraphIndex < article.paragraphs.length
        ? article.paragraphs[paragraphIndex]
        : '';
    final db = await _db.database;

    if (!forceRefresh) {
      final rows = await db.query(
        'paragraph_translations',
        where: 'article_id = ? AND paragraph_index = ?',
        whereArgs: [article.id, paragraphIndex],
        limit: 1,
      );
      if (rows.isNotEmpty) {
        sw.stop();
        final cached = AiParagraphTranslation.fromDb(
          rows.first,
        ).copyWith(fromCache: true, latencyMs: sw.elapsedMilliseconds);
        _trackInference(
          feature: 'paragraph_translate',
          model: cached.model,
          source: cached.source.wireName,
          cacheHit: true,
          latencyMs: sw.elapsedMilliseconds,
          totalTokens: 0,
          fallbackUsed: cached.source == AiProviderSource.offlineRule,
          articleId: article.id,
        );
        unawaited(
          _analytics.track(AnalyticsEventName.paragraphTranslate, {
            'article_id': article.id,
            'paragraph_index': paragraphIndex,
            'source': cached.source.wireName,
            'cache_hit': true,
            'latency_ms': sw.elapsedMilliseconds,
          }),
        );
        return cached;
      }
    }

    final net = _readNetwork();
    AiParagraphTranslation? generated;

    if (!net.isOffline && paragraph.isNotEmpty) {
      if (net.transportMode == SyncTransportMode.localServer) {
        generated = await _tryServerTranslateParagraph(
          baseUrl: net.serverBaseUrl,
          article: article,
          paragraphIndex: paragraphIndex,
          paragraph: paragraph,
          forceRefresh: forceRefresh,
        );
      }
      if (generated == null) {
        final directKey = await _ensureDirectKey();
        if (directKey != null && directKey.isNotEmpty) {
          generated = await _tryDirectGlmTranslateParagraph(
            apiKey: directKey,
            article: article,
            paragraphIndex: paragraphIndex,
            paragraph: paragraph,
          );
        }
      }
    }

    final result =
        generated ??
        OfflineAiFallbackGenerator.translateParagraph(
          articleId: article.id,
          paragraphIndex: paragraphIndex,
          paragraph: paragraph,
          dictionary: dictionary,
        );

    sw.stop();
    final withLatency = result.copyWith(latencyMs: sw.elapsedMilliseconds);

    if (withLatency.source != AiProviderSource.offlineRule) {
      await db.insert(
        'paragraph_translations',
        withLatency.toDb(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      _db.bumpRevision();
    }

    _trackInference(
      feature: 'paragraph_translate',
      model: withLatency.model,
      source: withLatency.source.wireName,
      cacheHit: false,
      latencyMs: sw.elapsedMilliseconds,
      totalTokens: withLatency.totalTokens,
      fallbackUsed: withLatency.source == AiProviderSource.offlineRule,
      articleId: article.id,
    );
    unawaited(
      _analytics.track(AnalyticsEventName.paragraphTranslate, {
        'article_id': article.id,
        'paragraph_index': paragraphIndex,
        'source': withLatency.source.wireName,
        'cache_hit': false,
        'latency_ms': sw.elapsedMilliseconds,
      }),
    );
    return withLatency;
  }

  Future<AiParagraphTranslation?> _tryServerTranslateParagraph({
    required String baseUrl,
    required Article article,
    required int paragraphIndex,
    required String paragraph,
    required bool forceRefresh,
  }) async {
    final jwt = _readJwt();
    if (jwt == null || jwt.isEmpty) return null;
    try {
      final resp = await _http
          .post(
            Uri.parse('$baseUrl/api/ai/translate-paragraph'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $jwt',
            },
            body: jsonEncode({
              'article_id': article.id,
              'article_title': article.title,
              'paragraph_index': paragraphIndex,
              'paragraph': paragraph,
              'force_refresh': forceRefresh,
            }),
          )
          .timeout(const Duration(seconds: 15));
      if (resp.statusCode != 200) return null;
      final body =
          jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
      final data = Map<String, dynamic>.from(body['data'] as Map);
      final zh = '${data['translation_zh'] ?? ''}'.trim();
      if (zh.isEmpty) return null;
      return AiParagraphTranslation(
        articleId: article.id,
        paragraphIndex: paragraphIndex,
        translationZh: zh,
        model: '${body['model'] ?? activeModel}',
        source: AiProviderSource.glmServer,
        totalTokens: (body['total_tokens'] as num?)?.toInt() ?? 0,
      );
    } catch (_) {
      return null;
    }
  }

  Future<AiParagraphTranslation?> _tryDirectGlmTranslateParagraph({
    required String apiKey,
    required Article article,
    required int paragraphIndex,
    required String paragraph,
  }) async {
    try {
      final resp = await _http
          .post(
            Uri.parse(activeBaseUrl),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $apiKey',
            },
            body: jsonEncode({
              'model': activeModel,
              'temperature': 0.2,
              'response_format': {'type': 'json_object'},
              'messages': [
                {
                  'role': 'system',
                  'content':
                      'You are an expert English-to-Chinese literary and technical translator. Return strictly valid JSON with a single key "translation_zh" containing a natural, accurate Simplified Chinese translation of the given English paragraph.',
                },
                {
                  'role': 'user',
                  'content':
                      'Article: "${article.title}"\nParagraph: $paragraph',
                },
              ],
            }),
          )
          .timeout(const Duration(seconds: 18));
      if (resp.statusCode < 200 || resp.statusCode >= 300) return null;
      final body =
          jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
      final content = _extractContent(body);
      if (content == null) return null;
      final data = _extractJsonObject(content);
      final zh = '${data['translation_zh'] ?? ''}'.trim();
      if (zh.isEmpty) return null;
      final tokens =
          ((body['usage'] as Map?)?['total_tokens'] as num?)?.toInt() ?? 0;
      return AiParagraphTranslation(
        articleId: article.id,
        paragraphIndex: paragraphIndex,
        translationZh: zh,
        model: '${body['model'] ?? activeModel}',
        source: AiProviderSource.glmDirect,
        totalTokens: tokens,
      );
    } catch (_) {
      return null;
    }
  }

  /// Quick connectivity probe for the Debug Panel so users can verify their GLM key immediately.
  Future<({bool ok, String message, int latencyMs})> testGlmConnection() async {
    final sw = Stopwatch()..start();
    final net = _readNetwork();
    if (net.isOffline) {
      return (ok: false, message: '当前处于模拟离线模式，请先关闭飞行模式', latencyMs: 0);
    }

    final directKey = await _ensureDirectKey();
    if (net.transportMode == SyncTransportMode.localServer &&
        (directKey == null || directKey.isEmpty)) {
      try {
        final resp = await _http
            .get(Uri.parse('${net.serverBaseUrl}/api/ai/status'))
            .timeout(const Duration(seconds: 5));
        sw.stop();
        if (resp.statusCode == 200) {
          final body = jsonDecode(resp.body) as Map<String, dynamic>;
          final configured = body['configured'] == true;
          final model = body['model'] ?? activeModel;
          return (
            ok: configured,
            message: configured
                ? 'Node 后端 GLM 代理已就绪 ($model · ${sw.elapsedMilliseconds}ms)'
                : 'Node 后端未设置 ZHIPU_API_KEY 环境变量（已自动走离线兜底）',
            latencyMs: sw.elapsedMilliseconds,
          );
        }
        return (
          ok: false,
          message: 'Node 后端返回 HTTP ${resp.statusCode}',
          latencyMs: sw.elapsedMilliseconds,
        );
      } catch (e) {
        sw.stop();
        return (
          ok: false,
          message: '无法连接 Node 后端：$e',
          latencyMs: sw.elapsedMilliseconds,
        );
      }
    }

    if (directKey == null || directKey.isEmpty) {
      return (
        ok: false,
        message: '尚未配置个人 GLM API Key（未配置时自动使用离线确定性引擎）',
        latencyMs: 0,
      );
    }

    try {
      final resp = await _http
          .post(
            Uri.parse(activeBaseUrl),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $directKey',
            },
            body: jsonEncode({
              'model': activeModel,
              'messages': [
                {'role': 'system', 'content': 'Return JSON {"pong": true}.'},
                {'role': 'user', 'content': 'ping'},
              ],
              'temperature': 0.1,
              'max_tokens': 32,
              'response_format': {'type': 'json_object'},
            }),
          )
          .timeout(const Duration(seconds: 12));
      sw.stop();
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        return (
          ok: true,
          message: 'GLM 直连成功 ($activeModel · ${sw.elapsedMilliseconds} ms)',
          latencyMs: sw.elapsedMilliseconds,
        );
      }
      return (
        ok: false,
        message: 'GLM 返回 HTTP ${resp.statusCode}：请检查 API Key 或模型权限',
        latencyMs: sw.elapsedMilliseconds,
      );
    } catch (e) {
      sw.stop();
      return (
        ok: false,
        message: 'GLM 请求异常：$e',
        latencyMs: sw.elapsedMilliseconds,
      );
    }
  }

  Future<AiWordExplanation?> _tryServerWordExplain({
    required String baseUrl,
    required String rawWord,
    required String contextSentence,
    required String articleTitle,
    required bool forceRefresh,
  }) async {
    final jwt = _readJwt();
    if (jwt == null || jwt.isEmpty) return null;
    try {
      final resp = await _http
          .post(
            Uri.parse('$baseUrl/api/ai/word-explain'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $jwt',
            },
            body: jsonEncode({
              'word': rawWord,
              'context_sentence': contextSentence,
              'article_title': articleTitle,
              'force_refresh': forceRefresh,
            }),
          )
          .timeout(const Duration(seconds: 15));
      if (resp.statusCode != 200) return null;
      final body =
          jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
      final data = Map<String, dynamic>.from(body['data'] as Map);
      return _parseWordExplanation(
        rawWord: rawWord,
        data: data,
        model: '${body['model'] ?? activeModel}',
        source: AiProviderSource.glmServer,
        totalTokens: (body['total_tokens'] as num?)?.toInt() ?? 0,
      );
    } catch (_) {
      return null;
    }
  }

  Future<AiWordExplanation?> _tryDirectGlmWordExplain({
    required String apiKey,
    required String rawWord,
    required String contextSentence,
    required String articleTitle,
  }) async {
    try {
      final resp = await _http
          .post(
            Uri.parse(activeBaseUrl),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $apiKey',
            },
            body: jsonEncode({
              'model': activeModel,
              'temperature': 0.2,
              'response_format': {'type': 'json_object'},
              'messages': [
                {
                  'role': 'system',
                  'content':
                      'You are an expert bilingual English reading tutor. Return strictly valid JSON with keys: "contextual_meaning_zh" (concise Chinese meaning in this exact sentence), "contextual_meaning_en" (short English definition), "grammar_note" (1 Chinese sentence explaining usage in this sentence), "collocations" (array of 2-3 natural English phrases), "memory_tip" (1 concise Chinese memory tip).',
                },
                {
                  'role': 'user',
                  'content':
                      'Word: "$rawWord"\nArticle: "$articleTitle"\nSentence: "$contextSentence"',
                },
              ],
            }),
          )
          .timeout(const Duration(seconds: 18));
      if (resp.statusCode < 200 || resp.statusCode >= 300) return null;
      final body =
          jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
      final content = _extractContent(body);
      if (content == null) return null;
      final data = _extractJsonObject(content);
      final tokens =
          ((body['usage'] as Map?)?['total_tokens'] as num?)?.toInt() ?? 0;
      return _parseWordExplanation(
        rawWord: rawWord,
        data: data,
        model: '${body['model'] ?? activeModel}',
        source: AiProviderSource.glmDirect,
        totalTokens: tokens,
      );
    } catch (_) {
      return null;
    }
  }

  Future<ArticleAiEnrichment?> _tryServerAnalyzeArticle({
    required String baseUrl,
    required Article article,
    required ReadabilityAnalysis baseline,
    required bool forceRefresh,
  }) async {
    final jwt = _readJwt();
    if (jwt == null || jwt.isEmpty) return null;
    try {
      final resp = await _http
          .post(
            Uri.parse('$baseUrl/api/ai/analyze-article'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $jwt',
            },
            body: jsonEncode({
              'article_id': article.id,
              'title': article.title,
              'paragraphs': article.paragraphs,
              'baseline_cefr': baseline.suggestedCefr,
              'baseline_fk_grade': baseline.fleschKincaidGrade,
              'force_refresh': forceRefresh,
            }),
          )
          .timeout(const Duration(seconds: 25));
      if (resp.statusCode != 200) return null;
      final body =
          jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
      final data = Map<String, dynamic>.from(body['data'] as Map);
      return _parseArticleEnrichment(
        article: article,
        baseline: baseline,
        data: data,
        model: '${body['model'] ?? activeModel}',
        source: AiProviderSource.glmServer,
        totalTokens: (body['total_tokens'] as num?)?.toInt() ?? 0,
      );
    } catch (_) {
      return null;
    }
  }

  Future<ArticleAiEnrichment?> _tryDirectGlmAnalyzeArticle({
    required String apiKey,
    required Article article,
    required ReadabilityAnalysis baseline,
  }) async {
    try {
      final indexedBody = [
        for (int i = 0; i < article.paragraphs.length; i++)
          '[Paragraph $i] ${article.paragraphs[i]}',
      ].join('\n\n');
      final trimmedBody = indexedBody.length > 6500
          ? indexedBody.substring(0, 6500)
          : indexedBody;

      final resp = await _http
          .post(
            Uri.parse(activeBaseUrl),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $apiKey',
            },
            body: jsonEncode({
              'model': activeModel,
              'temperature': 0.25,
              'response_format': {'type': 'json_object'},
              'messages': [
                {
                  'role': 'system',
                  'content':
                      'You are an English reading curriculum designer. Analyze the numbered paragraphs and return strictly valid JSON with keys: "summary_zh" (2-sentence Chinese executive summary), "takeaways" (array of 3 concise Chinese+English bullet points), "cefr_level" (one of "A2","B1","B2","C1", anchored around the readability baseline), "cefr_rationale" (1 Chinese sentence explaining lexical/syntactic difficulty), and "quiz" (array of exactly 3 English multiple-choice comprehension questions: 1 main_idea, 1 detail, 1 vocab; each with "question", "options" [4 strings], "answer_index" [0-3], "explanation" [Chinese], "evidence_paragraph_index" [integer paragraph index], "skill_type").',
                },
                {
                  'role': 'user',
                  'content':
                      'Title: ${article.title}\nBaseline Readability: FK=${baseline.fleschKincaidGrade}, Suggested CEFR=${baseline.suggestedCefr}\n\n$trimmedBody',
                },
              ],
            }),
          )
          .timeout(const Duration(seconds: 28));
      if (resp.statusCode < 200 || resp.statusCode >= 300) return null;
      final body =
          jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
      final content = _extractContent(body);
      if (content == null) return null;
      final data = _extractJsonObject(content);
      final tokens =
          ((body['usage'] as Map?)?['total_tokens'] as num?)?.toInt() ?? 0;
      return _parseArticleEnrichment(
        article: article,
        baseline: baseline,
        data: data,
        model: '${body['model'] ?? activeModel}',
        source: AiProviderSource.glmDirect,
        totalTokens: tokens,
      );
    } catch (_) {
      return null;
    }
  }

  AiWordExplanation? _parseWordExplanation({
    required String rawWord,
    required Map<String, dynamic> data,
    required String model,
    required AiProviderSource source,
    required int totalTokens,
  }) {
    final zh = '${data['contextual_meaning_zh'] ?? ''}'.trim();
    if (zh.isEmpty) return null;
    final en = '${data['contextual_meaning_en'] ?? ''}'.trim();
    final grammar = '${data['grammar_note'] ?? ''}'.trim();
    final tip = '${data['memory_tip'] ?? ''}'.trim();
    final collocations = (data['collocations'] as List<dynamic>? ?? [])
        .map((e) => '$e'.trim())
        .where((e) => e.isNotEmpty)
        .take(3)
        .toList(growable: false);
    return AiWordExplanation(
      word: rawWord,
      contextualMeaningZh: zh,
      contextualMeaningEn: en,
      grammarNote: grammar.isEmpty ? '结合当前语境理解该词在句中的语义侧重。' : grammar,
      collocations: collocations,
      memoryTip: tip.isEmpty ? '结合所在原文例句复述加深记忆。' : tip,
      model: model,
      source: source,
      totalTokens: totalTokens,
    );
  }

  ArticleAiEnrichment? _parseArticleEnrichment({
    required Article article,
    required ReadabilityAnalysis baseline,
    required Map<String, dynamic> data,
    required String model,
    required AiProviderSource source,
    required int totalTokens,
  }) {
    final summaryZh = '${data['summary_zh'] ?? ''}'.trim();
    if (summaryZh.isEmpty) return null;

    const validLevels = {'A2', 'B1', 'B2', 'C1'};
    final rawLevel = '${data['cefr_level'] ?? ''}'.trim().toUpperCase();
    final cefrLevel = validLevels.contains(rawLevel)
        ? rawLevel
        : baseline.suggestedCefr;

    final takeaways = (data['takeaways'] as List<dynamic>? ?? [])
        .map((e) => '$e'.trim())
        .where((e) => e.isNotEmpty)
        .take(4)
        .toList(growable: false);

    final maxParaIdx = article.paragraphs.isEmpty
        ? 0
        : article.paragraphs.length - 1;
    final rawQuiz = (data['quiz'] as List<dynamic>? ?? []);
    final quiz = rawQuiz
        .take(3)
        .map(
          (q) => AiQuizQuestion.fromJson(
            Map<String, dynamic>.from(q as Map),
            maxParagraphIndex: maxParaIdx,
          ),
        )
        .where((q) => q.question.isNotEmpty)
        .toList(growable: false);

    final fallback = OfflineAiFallbackGenerator.enrichArticle(
      articleId: article.id,
      title: article.title,
      summary: article.summary,
      paragraphs: article.paragraphs,
    );

    return ArticleAiEnrichment(
      articleId: article.id,
      summaryZh: summaryZh,
      takeaways: takeaways.isNotEmpty ? takeaways : fallback.takeaways,
      cefrLevel: cefrLevel,
      cefrRationale: '${data['cefr_rationale'] ?? ''}'.trim().isNotEmpty
          ? '${data['cefr_rationale']}'.trim()
          : baseline.rationale,
      fleschKincaidGrade: baseline.fleschKincaidGrade,
      quiz: quiz.isNotEmpty ? quiz : fallback.quiz,
      model: model,
      source: source,
      totalTokens: totalTokens,
    );
  }

  String? _extractContent(Map<String, dynamic> body) {
    final choices = body['choices'] as List<dynamic>?;
    if (choices == null || choices.isEmpty) return null;
    final msg = (choices.first as Map)['message'] as Map?;
    return msg?['content'] as String?;
  }

  Map<String, dynamic> _extractJsonObject(String raw) {
    final trimmed = raw.trim();
    final fenced = RegExp(
      r'```(?:json)?\s*([\s\S]*?)```',
      caseSensitive: false,
    ).firstMatch(trimmed);
    final candidate = fenced != null ? fenced.group(1)!.trim() : trimmed;
    try {
      return Map<String, dynamic>.from(jsonDecode(candidate) as Map);
    } catch (_) {
      final start = candidate.indexOf('{');
      final end = candidate.lastIndexOf('}');
      if (start >= 0 && end > start) {
        return Map<String, dynamic>.from(
          jsonDecode(candidate.substring(start, end + 1)) as Map,
        );
      }
      rethrow;
    }
  }

  void _trackInference({
    required String feature,
    required String model,
    required String source,
    required bool cacheHit,
    required int latencyMs,
    required int totalTokens,
    required bool fallbackUsed,
    required String articleId,
  }) {
    unawaited(
      _analytics.track(AnalyticsEventName.aiInference, {
        'feature': feature,
        'model': model,
        'source': source,
        'cache_hit': cacheHit,
        'latency_ms': latencyMs,
        'total_tokens': totalTokens,
        'fallback_used': fallbackUsed,
        'article_id': articleId,
      }),
    );
  }
}
