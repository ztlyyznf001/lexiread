import 'dart:convert';

enum AiProviderSource {
  glmServer('glm_server', 'GLM 后端代理'),
  glmDirect('glm_direct', 'GLM 直连'),
  offlineRule('offline_rule', '离线规则兜底');

  const AiProviderSource(this.wireName, this.label);
  final String wireName;
  final String label;

  static AiProviderSource fromWire(String? raw) {
    return AiProviderSource.values.firstWhere(
      (s) => s.wireName == raw,
      orElse: () => AiProviderSource.offlineRule,
    );
  }
}

class AiWordExplanation {
  const AiWordExplanation({
    required this.word,
    required this.contextualMeaningZh,
    required this.contextualMeaningEn,
    required this.grammarNote,
    required this.collocations,
    required this.memoryTip,
    required this.model,
    required this.source,
    this.fromCache = false,
    this.latencyMs = 0,
    this.totalTokens = 0,
  });

  final String word;
  final String contextualMeaningZh;
  final String contextualMeaningEn;
  final String grammarNote;
  final List<String> collocations;
  final String memoryTip;
  final String model;
  final AiProviderSource source;
  final bool fromCache;
  final int latencyMs;
  final int totalTokens;

  AiWordExplanation copyWith({bool? fromCache, int? latencyMs}) {
    return AiWordExplanation(
      word: word,
      contextualMeaningZh: contextualMeaningZh,
      contextualMeaningEn: contextualMeaningEn,
      grammarNote: grammarNote,
      collocations: collocations,
      memoryTip: memoryTip,
      model: model,
      source: source,
      fromCache: fromCache ?? this.fromCache,
      latencyMs: latencyMs ?? this.latencyMs,
      totalTokens: totalTokens,
    );
  }

  factory AiWordExplanation.fromDb(Map<String, Object?> row) {
    final rawCol = row['collocations_json'] as String? ?? '[]';
    final decoded = (jsonDecode(rawCol) as List<dynamic>)
        .map((e) => '$e')
        .toList(growable: false);
    return AiWordExplanation(
      word: row['raw_word'] as String,
      contextualMeaningZh: row['contextual_meaning_zh'] as String,
      contextualMeaningEn: row['contextual_meaning_en'] as String,
      grammarNote: row['grammar_note'] as String,
      collocations: decoded,
      memoryTip: row['memory_tip'] as String,
      model: row['model'] as String,
      source: AiProviderSource.fromWire(row['source'] as String?),
      fromCache: true,
    );
  }

  Map<String, Object?> toDb({
    required String wordNormalized,
    required String contextHash,
    required String contextSentence,
  }) => {
    'word_normalized': wordNormalized,
    'context_hash': contextHash,
    'raw_word': word,
    'context_sentence': contextSentence,
    'contextual_meaning_zh': contextualMeaningZh,
    'contextual_meaning_en': contextualMeaningEn,
    'grammar_note': grammarNote,
    'collocations_json': jsonEncode(collocations),
    'memory_tip': memoryTip,
    'model': model,
    'source': source.wireName,
    'created_at': DateTime.now().millisecondsSinceEpoch,
  };
}

class AiQuizQuestion {
  const AiQuizQuestion({
    required this.question,
    required this.options,
    required this.answerIndex,
    required this.explanation,
    required this.evidenceParagraphIndex,
    this.skillType = 'comprehension',
  });

  final String question;
  final List<String> options;
  final int answerIndex;
  final String explanation;
  final int evidenceParagraphIndex;
  final String skillType;

  factory AiQuizQuestion.fromJson(
    Map<String, dynamic> json, {
    required int maxParagraphIndex,
  }) {
    final opts = (json['options'] as List<dynamic>? ?? [])
        .map((e) => '$e'.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    final safeOpts = opts.length >= 4
        ? opts.take(4).toList()
        : [...opts, for (int i = opts.length; i < 4; i++) 'Option ${i + 1}'];
    final rawAns = (json['answer_index'] as num?)?.toInt() ?? 0;
    final rawPara = (json['evidence_paragraph_index'] as num?)?.toInt() ?? 0;
    return AiQuizQuestion(
      question: '${json['question'] ?? ''}'.trim(),
      options: safeOpts,
      answerIndex: rawAns.clamp(0, 3),
      explanation: '${json['explanation'] ?? ''}'.trim(),
      evidenceParagraphIndex: maxParagraphIndex <= 0
          ? 0
          : rawPara.clamp(0, maxParagraphIndex),
      skillType: '${json['skill_type'] ?? 'comprehension'}',
    );
  }

  Map<String, dynamic> toJson() => {
    'question': question,
    'options': options,
    'answer_index': answerIndex,
    'explanation': explanation,
    'evidence_paragraph_index': evidenceParagraphIndex,
    'skill_type': skillType,
  };
}

class ArticleAiEnrichment {
  const ArticleAiEnrichment({
    required this.articleId,
    required this.summaryZh,
    required this.takeaways,
    required this.cefrLevel,
    required this.cefrRationale,
    required this.fleschKincaidGrade,
    required this.quiz,
    required this.model,
    required this.source,
    this.fromCache = false,
    this.latencyMs = 0,
    this.totalTokens = 0,
  });

  final String articleId;
  final String summaryZh;
  final List<String> takeaways;
  final String cefrLevel;
  final String cefrRationale;
  final double fleschKincaidGrade;
  final List<AiQuizQuestion> quiz;
  final String model;
  final AiProviderSource source;
  final bool fromCache;
  final int latencyMs;
  final int totalTokens;

  ArticleAiEnrichment copyWith({bool? fromCache, int? latencyMs}) {
    return ArticleAiEnrichment(
      articleId: articleId,
      summaryZh: summaryZh,
      takeaways: takeaways,
      cefrLevel: cefrLevel,
      cefrRationale: cefrRationale,
      fleschKincaidGrade: fleschKincaidGrade,
      quiz: quiz,
      model: model,
      source: source,
      fromCache: fromCache ?? this.fromCache,
      latencyMs: latencyMs ?? this.latencyMs,
      totalTokens: totalTokens,
    );
  }

  factory ArticleAiEnrichment.fromDb(
    Map<String, Object?> row, {
    int maxParagraphIndex = 20,
  }) {
    final takeaways =
        (jsonDecode(row['takeaways_json'] as String? ?? '[]') as List<dynamic>)
            .map((e) => '$e')
            .toList(growable: false);
    final quizRaw =
        jsonDecode(row['quiz_json'] as String? ?? '[]') as List<dynamic>;
    final quiz = quizRaw
        .map(
          (q) => AiQuizQuestion.fromJson(
            Map<String, dynamic>.from(q as Map),
            maxParagraphIndex: maxParagraphIndex,
          ),
        )
        .toList(growable: false);

    return ArticleAiEnrichment(
      articleId: row['article_id'] as String,
      summaryZh: row['summary_zh'] as String,
      takeaways: takeaways,
      cefrLevel: row['cefr_level'] as String,
      cefrRationale: row['cefr_rationale'] as String,
      fleschKincaidGrade: (row['flesch_kincaid_grade'] as num).toDouble(),
      quiz: quiz,
      model: row['model'] as String,
      source: AiProviderSource.fromWire(row['source'] as String?),
      fromCache: true,
    );
  }

  Map<String, Object?> toDb() => {
    'article_id': articleId,
    'summary_zh': summaryZh,
    'takeaways_json': jsonEncode(takeaways),
    'cefr_level': cefrLevel,
    'cefr_rationale': cefrRationale,
    'flesch_kincaid_grade': fleschKincaidGrade,
    'quiz_json': jsonEncode(quiz.map((q) => q.toJson()).toList()),
    'model': model,
    'source': source.wireName,
    'updated_at': DateTime.now().millisecondsSinceEpoch,
  };
}

class ReadabilityAnalysis {
  const ReadabilityAnalysis({
    required this.wordCount,
    required this.sentenceCount,
    required this.avgWordsPerSentence,
    required this.avgSyllablesPerWord,
    required this.longWordRatio,
    required this.fleschKincaidGrade,
    required this.estimatedMinutes,
    required this.suggestedCefr,
    required this.rationale,
  });

  final int wordCount;
  final int sentenceCount;
  final double avgWordsPerSentence;
  final double avgSyllablesPerWord;
  final double longWordRatio;
  final double fleschKincaidGrade;
  final int estimatedMinutes;
  final String suggestedCefr;
  final String rationale;
}

class AiParagraphTranslation {
  const AiParagraphTranslation({
    required this.articleId,
    required this.paragraphIndex,
    required this.translationZh,
    required this.model,
    required this.source,
    this.fromCache = false,
    this.latencyMs = 0,
    this.totalTokens = 0,
  });

  final String articleId;
  final int paragraphIndex;
  final String translationZh;
  final String model;
  final AiProviderSource source;
  final bool fromCache;
  final int latencyMs;
  final int totalTokens;

  AiParagraphTranslation copyWith({bool? fromCache, int? latencyMs}) {
    return AiParagraphTranslation(
      articleId: articleId,
      paragraphIndex: paragraphIndex,
      translationZh: translationZh,
      model: model,
      source: source,
      fromCache: fromCache ?? this.fromCache,
      latencyMs: latencyMs ?? this.latencyMs,
      totalTokens: totalTokens,
    );
  }

  factory AiParagraphTranslation.fromDb(Map<String, Object?> row) {
    return AiParagraphTranslation(
      articleId: row['article_id'] as String,
      paragraphIndex: (row['paragraph_index'] as num).toInt(),
      translationZh: row['translation_zh'] as String,
      model: row['model'] as String,
      source: AiProviderSource.fromWire(row['source'] as String?),
      fromCache: true,
    );
  }

  Map<String, Object?> toDb() => {
    'article_id': articleId,
    'paragraph_index': paragraphIndex,
    'translation_zh': translationZh,
    'source': source.wireName,
    'model': model,
    'updated_at': DateTime.now().millisecondsSinceEpoch,
  };
}
