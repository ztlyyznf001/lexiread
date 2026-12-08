import 'dart:math';

import '../../features/vocabulary/dictionary_service.dart';
import 'ai_models.dart';

/// Deterministic 0ms offline readability & CEFR baseline grader.
///
/// Combines Flesch-Kincaid Grade Level, average sentence length, and long/academic
/// vocabulary density (`>= 8` letters) to produce a stable, explainable baseline
/// (`A2` / `B1` / `B2` / `C1`). Serves both as the offline fallback and as an anchor
/// prompt signal for GLM hybrid CEFR grading so LLM ratings never wildly oscillate.
class ReadabilityGrader {
  static final RegExp _wordRegExp = RegExp(r"[A-Za-z]+(?:'[A-Za-z]+)?");
  static final RegExp _sentenceSplitRegExp = RegExp(r'[.!?]+');
  static final RegExp _vowelGroupRegExp = RegExp(r'[aeiouy]+');

  static ReadabilityAnalysis analyze(List<String> paragraphs) {
    final fullText = paragraphs.join(' ').trim();
    final words = _wordRegExp
        .allMatches(fullText)
        .map((m) => m.group(0)!)
        .toList();
    final wordCount = max(1, words.length);

    final rawSentences = fullText
        .split(_sentenceSplitRegExp)
        .map((s) => s.trim())
        .where((s) => s.length >= 6)
        .toList();
    final sentenceCount = max(1, rawSentences.length);

    int totalSyllables = 0;
    int longWords = 0;
    for (final w in words) {
      totalSyllables += countSyllables(w);
      if (w.length >= 8) longWords++;
    }

    final avgWps = wordCount / sentenceCount;
    final avgSpw = totalSyllables / wordCount;
    final longRatio = longWords / wordCount;
    final fkGrade = (0.39 * avgWps + 11.8 * avgSpw - 15.59).clamp(2.0, 18.0);
    final composite = fkGrade + (longRatio * 10.0);

    final String cefr;
    final String label;
    if (composite < 8.2) {
      cefr = 'A2';
      label = '基础日常';
    } else if (composite < 11.4) {
      cefr = 'B1';
      label = '中级进阶';
    } else if (composite < 14.4) {
      cefr = 'B2';
      label = '中高级精读';
    } else {
      cefr = 'C1';
      label = '高级学术';
    }

    final estMinutes = max(1, (wordCount / 165.0).ceil());
    final rationale =
        'FK 可读性 ${fkGrade.toStringAsFixed(1)} 级 · 均句长 ${avgWps.toStringAsFixed(1)} 词 · '
        '长难词占比 ${(longRatio * 100).toStringAsFixed(1)}%，综合判定 $cefr（$label）';

    return ReadabilityAnalysis(
      wordCount: words.length,
      sentenceCount: sentenceCount,
      avgWordsPerSentence: avgWps,
      avgSyllablesPerWord: avgSpw,
      longWordRatio: longRatio,
      fleschKincaidGrade: double.parse(fkGrade.toStringAsFixed(1)),
      estimatedMinutes: estMinutes,
      suggestedCefr: cefr,
      rationale: rationale,
    );
  }

  static int countSyllables(String rawWord) {
    final w = rawWord.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
    if (w.length <= 3) return 1;
    var trimmed = w;
    if (trimmed.endsWith('e') && !trimmed.endsWith('le')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    final matches = _vowelGroupRegExp.allMatches(trimmed).length;
    return max(1, matches);
  }

  /// Splits raw pasted English text into clean paragraphs.
  static List<String> splitParagraphs(String rawText) {
    final normalized = rawText.replaceAll('\r\n', '\n').trim();
    if (normalized.isEmpty) return const [];
    final blocks = normalized
        .split(RegExp(r'\n\s*\n+'))
        .map((p) => p.replaceAll(RegExp(r'\s+'), ' ').trim())
        .where((p) => p.isNotEmpty)
        .toList();
    if (blocks.length >= 2) return blocks;
    // Fallback: single-line breaks if user pasted newline-separated paragraphs
    final lines = normalized
        .split('\n')
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .toList();
    return lines.isNotEmpty ? lines : [normalized];
  }
}

/// Zero-network deterministic fallback generator used whenever the device is offline
/// or no GLM API key is configured, ensuring 100% functional closure with zero errors.
class OfflineAiFallbackGenerator {
  static AiWordExplanation explainWord({
    required String rawWord,
    required String contextSentence,
    required DictionaryLookupResult localLookup,
  }) {
    final entry = localLookup.entry;
    final cleanWord = rawWord.trim();
    final lower = cleanWord.toLowerCase();

    final grammarNote = switch (entry.partOfSpeech) {
      'v.' => '在当前句中作动词使用，注意主谓一致与时态语态搭配。',
      'adj.' => '在当前句中作形容词修饰核心名词，可关注其副词或名词派生形式。',
      'adv.' => '作副词修饰动词或整句，用于刻画动作方式、程度或逻辑态度。',
      'n.' => '在当前句中作名词成分，注意可数性及前后介词搭配。',
      _ => '结合所在从句语义理解其在上下文中的修辞与指代作用。',
    };

    final collocations = <String>[
      if (entry.partOfSpeech == 'v.') '$lower effectively',
      if (entry.partOfSpeech == 'adj.') '$lower approach',
      if (entry.partOfSpeech == 'n.') 'key $lower',
      'in the context of $lower',
    ].take(3).toList();

    final memoryTip = localLookup.isFromBundledDict
        ? '离线词库命中（原形 ${localLookup.matchedLemma}）：结合原文语境复述该句 1 遍记忆更牢。'
        : '暂未连接 GLM，已启用离线语境推断；在调试面板配置 GLM API Key 后可获取更细腻的一词多义精讲。';

    return AiWordExplanation(
      word: cleanWord,
      contextualMeaningZh: entry.meaningZh,
      contextualMeaningEn: entry.meaningEn,
      grammarNote: grammarNote,
      collocations: collocations,
      memoryTip: memoryTip,
      model: 'offline-rule-v1',
      source: AiProviderSource.offlineRule,
    );
  }

  static AiParagraphTranslation translateParagraph({
    required String articleId,
    required int paragraphIndex,
    required String paragraph,
    required DictionaryService dictionary,
  }) {
    final keyTerms = dictionary.extractParagraphKeyTerms(
      paragraph,
      maxItems: 6,
    );
    final sentences = paragraph
        .split(RegExp(r'(?<=[.!?])\s+'))
        .where((s) => s.trim().isNotEmpty)
        .length;
    final buf = StringBuffer();
    if (keyTerms.isNotEmpty) {
      buf.writeln('离线词库双语精解（共 $sentences 句 · 命中 ${keyTerms.length} 个核心词/短语）：');
      for (final term in keyTerms) {
        buf.writeln('• ${term.word}（${term.partOfSpeech}）：${term.meaningZh}');
      }
      buf.write('提示：在设置/调试面板连接 GLM 后可自动升级为整段流畅意译并离线缓存。');
    } else {
      buf.write(
        '该段共 $sentences 句，暂未连接 GLM 在线翻译；长按任意英文单词可即时查词或收词，配置 GLM 后支持整段智能意译。',
      );
    }
    return AiParagraphTranslation(
      articleId: articleId,
      paragraphIndex: paragraphIndex,
      translationZh: buf.toString().trim(),
      model: 'offline-gloss-v1',
      source: AiProviderSource.offlineRule,
    );
  }

  static ArticleAiEnrichment enrichArticle({
    required String articleId,
    required String title,
    required String summary,
    required List<String> paragraphs,
  }) {
    final readability = ReadabilityGrader.analyze(paragraphs);
    final firstSent = paragraphs.isNotEmpty
        ? _firstSentence(paragraphs.first)
        : summary;
    final midIdx = paragraphs.length >= 3 ? paragraphs.length ~/ 2 : 0;
    final lastIdx = max(0, paragraphs.length - 1);

    final takeaways = <String>[
      '核心主题：${summary.isNotEmpty ? summary : title}',
      if (paragraphs.length > 1)
        '关键论据（第 ${midIdx + 1} 段）：${_truncate(_firstSentence(paragraphs[midIdx]), 90)}',
      if (paragraphs.length > 2)
        '结论收束（第 ${lastIdx + 1} 段）：${_truncate(_firstSentence(paragraphs[lastIdx]), 90)}',
    ];

    final quiz = _buildOfflineQuiz(
      title: title,
      summary: summary.isNotEmpty ? summary : firstSent,
      paragraphs: paragraphs,
    );

    return ArticleAiEnrichment(
      articleId: articleId,
      summaryZh: summary.isNotEmpty
          ? '本文围绕《$title》展开，${readability.rationale}。摘要：$summary'
          : '本文围绕《$title》展开，共 ${readability.wordCount} 词（预计 ${readability.estimatedMinutes} 分钟），${readability.rationale}。',
      takeaways: takeaways,
      cefrLevel: readability.suggestedCefr,
      cefrRationale: readability.rationale,
      fleschKincaidGrade: readability.fleschKincaidGrade,
      quiz: quiz,
      model: 'offline-readability-v1',
      source: AiProviderSource.offlineRule,
    );
  }

  static List<AiQuizQuestion> _buildOfflineQuiz({
    required String title,
    required String summary,
    required List<String> paragraphs,
  }) {
    final safeParas = paragraphs.isEmpty ? [summary] : paragraphs;
    final p0 = _truncate(_firstSentence(safeParas.first), 88);
    final midIdx = safeParas.length >= 2 ? 1 : 0;
    final pMid = _truncate(_firstSentence(safeParas[midIdx]), 88);
    final lastIdx = safeParas.length - 1;
    final pLast = _truncate(_firstSentence(safeParas[lastIdx]), 88);

    // Pick a salient content word from paragraph 1/0 for contextual vocabulary check
    final targetParaIdx = safeParas.length >= 2 ? 1 : 0;
    final salientWord = _pickSalientWord(safeParas[targetParaIdx]);

    return [
      AiQuizQuestion(
        question: '1. What is the central theme introduced in "$title"?',
        options: [
          p0,
          'A historical timeline of nineteenth-century maritime trade routes.',
          'An argument to eliminate all written communication in modern teams.',
          'A technical manual strictly about residential plumbing fixtures.',
        ],
        answerIndex: 0,
        explanation: '首段直接点明了文章的核心主题与切入背景，可点击下方按钮跳回第 1 段对照原文。',
        evidenceParagraphIndex: 0,
        skillType: 'main_idea',
      ),
      AiQuizQuestion(
        question:
            '2. Which statement best aligns with the reasoning developed in Paragraph ${midIdx + 1}?',
        options: [
          'The author insists no practical trade-offs exist in this domain.',
          pMid,
          'The passage concludes that measurable evidence should be ignored.',
          'The section focuses solely on weather patterns in polar regions.',
        ],
        answerIndex: 1,
        explanation: '第 ${midIdx + 1} 段围绕该核心观点展开论证，其余选项均为与原文相悖的干扰项。',
        evidenceParagraphIndex: midIdx,
        skillType: 'detail',
      ),
      AiQuizQuestion(
        question:
            '3. How does the closing section (Paragraph ${lastIdx + 1}) reinforce the passage—and why does "$salientWord" matter in context?',
        options: [
          'It contradicts the opening thesis completely.',
          'It introduces an unrelated fictional character.',
          'It synthesizes the core takeaway: "$pLast"',
          'It advises readers to stop practicing deliberate reading.',
        ],
        answerIndex: 2,
        explanation:
            '末段（第 ${lastIdx + 1} 段）对全文主题进行了收束与升华，同时关键词 "$salientWord" 在文中承担核心语义锚点作用。',
        evidenceParagraphIndex: lastIdx,
        skillType: 'vocab',
      ),
    ];
  }

  static String _firstSentence(String para) {
    final m = RegExp(r'^[^.!?]+[.!?]?').firstMatch(para.trim());
    return (m?.group(0) ?? para).trim();
  }

  static String _truncate(String s, int maxLen) {
    if (s.length <= maxLen) return s;
    return '${s.substring(0, maxLen - 1).trimRight()}…';
  }

  static String _pickSalientWord(String para) {
    final words = RegExp(
      r'[A-Za-z]{6,}',
    ).allMatches(para).map((m) => m.group(0)!).toList();
    if (words.isEmpty) return 'context';
    words.sort((a, b) => b.length.compareTo(a.length));
    return words.first;
  }
}
