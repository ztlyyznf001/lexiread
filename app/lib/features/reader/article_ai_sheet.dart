import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/theme.dart';
import '../../core/ai/ai_models.dart';
import '../../core/db/models.dart';

/// Editorial bottom sheet presenting GLM-powered (or offline-cached/fallback)
/// Article Executive Summary, Hybrid CEFR Difficulty Grading, and a 3-question
/// Reading Comprehension Quiz with 1-tap Jump-to-Evidence Paragraph navigation.
class ArticleAiSheet extends StatefulWidget {
  const ArticleAiSheet({
    super.key,
    required this.article,
    required this.palette,
    required this.loadEnrichment,
    required this.onQuizSubmitted,
    required this.onJumpToParagraph,
    this.initialTabIndex = 0,
  });

  final Article article;
  final LexiPalette palette;
  final Future<ArticleAiEnrichment> Function({bool forceRefresh})
  loadEnrichment;
  final void Function({
    required int score,
    required int total,
    required int durationMs,
    required ArticleAiEnrichment enrichment,
  })
  onQuizSubmitted;
  final ValueChanged<int> onJumpToParagraph;
  final int initialTabIndex;

  static Future<void> show(
    BuildContext context, {
    required Article article,
    required LexiPalette palette,
    required Future<ArticleAiEnrichment> Function({bool forceRefresh})
    loadEnrichment,
    required void Function({
      required int score,
      required int total,
      required int durationMs,
      required ArticleAiEnrichment enrichment,
    })
    onQuizSubmitted,
    required ValueChanged<int> onJumpToParagraph,
    int initialTabIndex = 0,
  }) {
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ArticleAiSheet(
        article: article,
        palette: palette,
        loadEnrichment: loadEnrichment,
        onQuizSubmitted: onQuizSubmitted,
        onJumpToParagraph: onJumpToParagraph,
        initialTabIndex: initialTabIndex,
      ),
    );
  }

  @override
  State<ArticleAiSheet> createState() => _ArticleAiSheetState();
}

class _ArticleAiSheetState extends State<ArticleAiSheet> {
  late int _tabIndex;
  ArticleAiEnrichment? _enrichment;
  bool _loading = true;
  String? _error;

  final Map<int, int> _selectedAnswers = {};
  bool _submitted = false;
  int _score = 0;
  final Stopwatch _quizStopwatch = Stopwatch();

  @override
  void initState() {
    super.initState();
    _tabIndex = widget.initialTabIndex;
    _fetch(forceRefresh: false);
  }

  Future<void> _fetch({required bool forceRefresh}) async {
    setState(() {
      _loading = true;
      _error = null;
      if (forceRefresh) {
        _selectedAnswers.clear();
        _submitted = false;
        _score = 0;
      }
    });
    try {
      final result = await widget.loadEnrichment(forceRefresh: forceRefresh);
      if (!mounted) return;
      setState(() {
        _enrichment = result;
        _loading = false;
      });
      if (_tabIndex == 1 && !_quizStopwatch.isRunning) {
        _quizStopwatch.start();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  void _switchTab(int idx) {
    HapticFeedback.selectionClick();
    setState(() => _tabIndex = idx);
    if (idx == 1 && !_quizStopwatch.isRunning && !_submitted) {
      _quizStopwatch.start();
    }
  }

  void _submitQuiz() {
    final data = _enrichment;
    if (data == null || data.quiz.isEmpty) return;
    _quizStopwatch.stop();
    int correct = 0;
    for (int i = 0; i < data.quiz.length; i++) {
      if (_selectedAnswers[i] == data.quiz[i].answerIndex) {
        correct++;
      }
    }
    HapticFeedback.mediumImpact();
    setState(() {
      _submitted = true;
      _score = correct;
    });
    widget.onQuizSubmitted(
      score: correct,
      total: data.quiz.length,
      durationMs: _quizStopwatch.elapsedMilliseconds,
      enrichment: data,
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.86;

    return Container(
      constraints: BoxConstraints(maxHeight: maxHeight),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
        border: Border(top: BorderSide(color: p.border)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: p.border,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 14, 10),
              child: Row(
                children: [
                  Icon(Icons.auto_awesome_rounded, size: 20, color: p.accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'GLM 精读助手',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: p.inkPrimary,
                      ),
                    ),
                  ),
                  if (_enrichment != null)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color:
                            _enrichment!.source == AiProviderSource.offlineRule
                            ? p.surfaceElevated
                            : p.success.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        _enrichment!.fromCache
                            ? 'SQLite 缓存 · ${_enrichment!.source.label}'
                            : '${_enrichment!.source.label} · ${_enrichment!.latencyMs}ms',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          color:
                              _enrichment!.source ==
                                  AiProviderSource.offlineRule
                              ? p.inkSecondary
                              : p.success,
                        ),
                      ),
                    ),
                  IconButton(
                    key: const Key('ai_sheet_refresh_btn'),
                    tooltip: '调用 GLM 重新生成',
                    onPressed: _loading
                        ? null
                        : () => _fetch(forceRefresh: true),
                    icon: Icon(
                      Icons.refresh_rounded,
                      size: 19,
                      color: p.inkSecondary,
                    ),
                  ),
                ],
              ),
            ),

            // Segmented tabs: Summary & Grading | Comprehension Quiz
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: p.background,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: p.border),
                ),
                child: Row(
                  children: [
                    _tabPill(
                      key: const Key('ai_tab_summary'),
                      label: '摘要与 CEFR 分级',
                      selected: _tabIndex == 0,
                      palette: p,
                      onTap: () => _switchTab(0),
                    ),
                    _tabPill(
                      key: const Key('ai_tab_quiz'),
                      label: '精读理解测验 (3 题)',
                      selected: _tabIndex == 1,
                      palette: p,
                      onTap: () => _switchTab(1),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),

            Flexible(
              child: _loading
                  ? Padding(
                      padding: const EdgeInsets.symmetric(vertical: 48),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          CircularProgressIndicator(color: p.accent),
                          const SizedBox(height: 14),
                          Text(
                            '正在分析文章结构与生成精读内容…',
                            style: TextStyle(
                              fontSize: 13.5,
                              color: p.inkSecondary,
                            ),
                          ),
                        ],
                      ),
                    )
                  : _error != null
                  ? Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        '生成失败：$_error',
                        style: TextStyle(color: p.danger),
                      ),
                    )
                  : _tabIndex == 0
                  ? _buildSummaryTab(p, _enrichment!)
                  : _buildQuizTab(p, _enrichment!),
            ),
          ],
        ),
      ),
    );
  }

  Widget _tabPill({
    required Key key,
    required String label,
    required bool selected,
    required LexiPalette palette,
    required VoidCallback onTap,
  }) {
    return Expanded(
      child: GestureDetector(
        key: key,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: selected ? palette.accent : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: selected ? Colors.white : palette.inkSecondary,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSummaryTab(LexiPalette p, ArticleAiEnrichment data) {
    final diffMeta = DifficultyMeta.byCode(data.cefrLevel);
    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 26),
      children: [
        // Hybrid CEFR Difficulty Grading Card
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: p.background,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: p.border),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: diffMeta.color.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  children: [
                    Text(
                      data.cefrLevel,
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w900,
                        color: diffMeta.color,
                      ),
                    ),
                    Text(
                      'FK ${data.fleschKincaidGrade.toStringAsFixed(1)}',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        fontFamily: 'Courier',
                        color: diffMeta.color,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '混合 CEFR 难度评估（算法基线 + GLM 语义校准）',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        color: p.inkPrimary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      data.cefrRationale,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.48,
                        color: p.inkSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        // Executive Summary
        Text(
          '中文核心摘要',
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w800,
            color: p.inkPrimary,
          ),
        ),
        const SizedBox(height: 6),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: p.background,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: p.border),
          ),
          child: Text(
            data.summaryZh,
            style: TextStyle(fontSize: 14, height: 1.55, color: p.inkPrimary),
          ),
        ),
        const SizedBox(height: 14),

        // Key Takeaways
        Text(
          '关键精读要点',
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w800,
            color: p.inkPrimary,
          ),
        ),
        const SizedBox(height: 8),
        for (int i = 0; i < data.takeaways.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 22,
                  height: 22,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: p.accentSoft,
                    shape: BoxShape.circle,
                  ),
                  child: Text(
                    '${i + 1}',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                      color: p.accent,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    data.takeaways[i],
                    style: TextStyle(
                      fontSize: 13.5,
                      height: 1.48,
                      color: p.inkPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: () => _switchTab(1),
            icon: const Icon(Icons.quiz_outlined, size: 18),
            label: const Text('开始 3 题阅读理解自测'),
            style: FilledButton.styleFrom(
              backgroundColor: p.accent,
              padding: const EdgeInsets.symmetric(vertical: 13),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(13),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildQuizTab(LexiPalette p, ArticleAiEnrichment data) {
    final questions = data.quiz;
    final allAnswered =
        questions.isNotEmpty && _selectedAnswers.length >= questions.length;

    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 26),
      children: [
        if (_submitted)
          Container(
            margin: const EdgeInsets.only(bottom: 14),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: (_score >= 2 ? p.success : p.warning).withValues(
                alpha: 0.14,
              ),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: (_score >= 2 ? p.success : p.warning).withValues(
                  alpha: 0.4,
                ),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  _score >= 2
                      ? Icons.emoji_events_rounded
                      : Icons.menu_book_rounded,
                  color: _score >= 2 ? p.success : p.warning,
                  size: 26,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '测验得分：$_score / ${questions.length}${_score >= 2 ? " · 理解达标！" : " · 建议回看错题段落"}',
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w800,
                          color: p.inkPrimary,
                        ),
                      ),
                      Text(
                        '已记录 quiz_submit 埋点 · 点击任意题目的「定位原文依据」可直达证据段',
                        style: TextStyle(fontSize: 11.5, color: p.inkSecondary),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

        for (int qi = 0; qi < questions.length; qi++) ...[
          _buildQuestionCard(p, qi, questions[qi]),
          const SizedBox(height: 12),
        ],

        if (!_submitted)
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              key: const Key('quiz_submit_btn'),
              onPressed: allAnswered ? _submitQuiz : null,
              icon: const Icon(Icons.check_circle_outline_rounded, size: 18),
              label: Text(
                allAnswered
                    ? '提交答案并查看解析'
                    : '请先完成全部 ${questions.length} 道题（已答 ${_selectedAnswers.length}/${questions.length}）',
              ),
              style: FilledButton.styleFrom(
                backgroundColor: p.accent,
                padding: const EdgeInsets.symmetric(vertical: 13),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(13),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildQuestionCard(LexiPalette p, int qi, AiQuizQuestion q) {
    final chosen = _selectedAnswers[qi];
    final skillLabel = switch (q.skillType) {
      'main_idea' => '主旨理解',
      'detail' => '细节推理',
      'vocab' => '语境词义',
      _ => '阅读理解',
    };

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: p.background,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: p.accentSoft,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  skillLabel,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: p.accent,
                  ),
                ),
              ),
              const Spacer(),
              Text(
                '依据第 ${q.evidenceParagraphIndex + 1} 段',
                style: TextStyle(fontSize: 11, color: p.inkMuted),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            q.question,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              height: 1.42,
              color: p.inkPrimary,
            ),
          ),
          const SizedBox(height: 10),
          for (int oi = 0; oi < q.options.length; oi++) ...[
            Builder(
              builder: (_) {
                final isSelected = chosen == oi;
                final isCorrect = oi == q.answerIndex;
                Color borderColor = p.border;
                Color bgColor = p.surface;
                if (_submitted) {
                  if (isCorrect) {
                    borderColor = p.success;
                    bgColor = p.success.withValues(alpha: 0.12);
                  } else if (isSelected && !isCorrect) {
                    borderColor = p.danger;
                    bgColor = p.danger.withValues(alpha: 0.12);
                  }
                } else if (isSelected) {
                  borderColor = p.accent;
                  bgColor = p.accentSoft;
                }
                const letters = ['A', 'B', 'C', 'D'];
                return GestureDetector(
                  key: Key('quiz_q${qi}_opt$oi'),
                  onTap: _submitted
                      ? null
                      : () {
                          HapticFeedback.selectionClick();
                          setState(() => _selectedAnswers[qi] = oi);
                        },
                  child: Container(
                    margin: const EdgeInsets.only(bottom: 7),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: bgColor,
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(color: borderColor, width: 1.2),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${letters[oi]}. ',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                            color: p.inkPrimary,
                          ),
                        ),
                        Expanded(
                          child: Text(
                            q.options[oi],
                            style: TextStyle(
                              fontSize: 13,
                              height: 1.4,
                              color: p.inkPrimary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ],
          if (_submitted) ...[
            const SizedBox(height: 6),
            Text(
              '解析：${q.explanation}',
              style: TextStyle(
                fontSize: 12.5,
                height: 1.45,
                color: p.inkSecondary,
              ),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                key: Key('quiz_jump_para_$qi'),
                onPressed: () {
                  Navigator.of(context).pop();
                  widget.onJumpToParagraph(q.evidenceParagraphIndex);
                },
                icon: Icon(
                  Icons.my_location_rounded,
                  size: 15,
                  color: p.accent,
                ),
                label: Text(
                  '定位原文第 ${q.evidenceParagraphIndex + 1} 段依据',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: p.accent,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
