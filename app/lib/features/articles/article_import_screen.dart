import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/ai/ai_models.dart';
import '../../core/ai/readability_grader.dart';
import '../../core/db/models.dart';
import '../../core/widgets/interactive_hero_route.dart';
import '../reader/reader_screen.dart';

/// Custom English Article Import screen:
/// - Paste any English article text (or tap 1-click sample)
/// - Live 0ms Flesch-Kincaid + CEFR readability baseline preview
/// - Imports into SQLite + FTS5 and invokes Zhipu GLM (or offline deterministic
///   fallback) to generate executive summary, calibrated CEFR grade, and 3-question quiz.
class ArticleImportScreen extends ConsumerStatefulWidget {
  const ArticleImportScreen({super.key});

  @override
  ConsumerState<ArticleImportScreen> createState() =>
      _ArticleImportScreenState();
}

class _ArticleImportScreenState extends ConsumerState<ArticleImportScreen> {
  final _titleCtrl = TextEditingController();
  final _bodyCtrl = TextEditingController();
  String _category = 'tech';
  bool _importing = false;
  ReadabilityAnalysis? _preview;

  static const _sampleTitle = 'How Edge Caching Reshapes Mobile Latency';
  static const _sampleBody =
      'Modern mobile readers rarely tolerate blank loading screens when stepping into an elevator or boarding a subway train. Moving both structured content and semantic indexes directly onto the device eliminates unpredictable tail latency and preserves cognitive flow.\n\n'
      'Rather than treating local storage as an ephemeral cache, pragmatic engineering teams design SQLite schemas as the primary source of truth. Mutations append to an idempotent outbox and synchronize incrementally whenever connectivity stabilizes.\n\n'
      'When paired with lightweight language models that cache explanations and comprehension quizzes on disk, learners receive personalized scaffolding at near-zero marginal latency even after disconnecting from the network.';

  @override
  void initState() {
    super.initState();
    _bodyCtrl.addListener(_recomputePreview);
  }

  @override
  void dispose() {
    _bodyCtrl.removeListener(_recomputePreview);
    _titleCtrl.dispose();
    _bodyCtrl.dispose();
    super.dispose();
  }

  void _recomputePreview() {
    final paras = ReadabilityGrader.splitParagraphs(_bodyCtrl.text);
    if (paras.isEmpty) {
      if (_preview != null) setState(() => _preview = null);
      return;
    }
    setState(() => _preview = ReadabilityGrader.analyze(paras));
  }

  void _fillSample() {
    HapticFeedback.selectionClick();
    _titleCtrl.text = _sampleTitle;
    _bodyCtrl.text = _sampleBody;
    setState(() => _category = 'tech');
  }

  Future<void> _submitImport() async {
    final title = _titleCtrl.text.trim();
    final paragraphs = ReadabilityGrader.splitParagraphs(_bodyCtrl.text);
    if (title.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('请先填写英文文章标题')));
      return;
    }
    if (paragraphs.isEmpty || (_preview?.wordCount ?? 0) < 12) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('请粘贴至少 12 个英文单词的正文段落')));
      return;
    }

    setState(() => _importing = true);
    try {
      final baseline = ReadabilityGrader.analyze(paragraphs);
      final repo = ref.read(articleRepositoryProvider);
      final ai = ref.read(aiServiceProvider);

      final created = await repo.importCustomArticle(
        title: title,
        category: _category,
        difficulty: baseline.suggestedCefr,
        summary: paragraphs.first.length > 120
            ? '${paragraphs.first.substring(0, 119)}…'
            : paragraphs.first,
        paragraphs: paragraphs,
        wordCount: baseline.wordCount,
        estimatedMinutes: baseline.estimatedMinutes,
      );

      // Run GLM (or offline deterministic fallback) for summary + CEFR + 3-question quiz
      final enrichment = await ai.enrichArticle(article: created);
      await repo.updateArticleAiMetadata(
        articleId: created.id,
        difficulty: enrichment.cefrLevel,
        summary: enrichment.summaryZh,
      );
      await ref
          .read(articleListProvider.notifier)
          .loadInitial(showBriefSkeleton: false);

      final updatedArticle = Article(
        id: created.id,
        title: created.title,
        subtitle: created.subtitle,
        summary: enrichment.summaryZh,
        category: created.category,
        difficulty: enrichment.cefrLevel,
        coverAsset: created.coverAsset,
        author: created.author,
        wordCount: created.wordCount,
        estimatedMinutes: created.estimatedMinutes,
        paragraphs: created.paragraphs,
        isCached: true,
        publishedAt: created.publishedAt,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      );

      if (!mounted) return;
      HapticFeedback.mediumImpact();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '导入成功！已定级 ${enrichment.cefrLevel} 并生成摘要与 3 题测验（${enrichment.source.label}）',
          ),
        ),
      );
      Navigator.of(context).pushReplacement(
        InteractiveHeroPageRoute(
          useSlideTransition: true,
          builder: (_) => ReaderScreen(
            articleId: updatedArticle.id,
            initialArticle: updatedArticle,
            source: 'custom_import',
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        setState(() => _importing = false);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('导入失败：$e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final prefs = ref.watch(readerPreferencesProvider);
    final palette = LexiPalette.of(context, prefs.themeMode);
    final ai = ref.watch(aiServiceProvider);

    return Scaffold(
      backgroundColor: palette.background,
      appBar: AppBar(
        title: const Text('导入自定义英文文章'),
        actions: [
          TextButton(
            key: const Key('import_sample_btn'),
            onPressed: _importing ? null : _fillSample,
            child: Text(
              '填入示例',
              style: TextStyle(
                color: palette.accent,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(18, 8, 18, 36),
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: palette.accentSoft.withValues(alpha: 0.6),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: palette.accent.withValues(alpha: 0.25)),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.auto_awesome_rounded,
                  size: 18,
                  color: palette.accent,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '当前 AI 通道：${ai.activeChannelSummary}\n导入后将自动写入本地 SQLite + FTS5 索引，支持离线精读与检索。',
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.45,
                      color: palette.inkPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          Text(
            '文章标题（英文）',
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w800,
              color: palette.inkPrimary,
            ),
          ),
          const SizedBox(height: 6),
          TextField(
            key: const Key('import_title_field'),
            controller: _titleCtrl,
            enabled: !_importing,
            decoration: const InputDecoration(
              hintText: '例如：How Edge Caching Reshapes Mobile Latency',
            ),
          ),
          const SizedBox(height: 16),

          Text(
            '文章分类',
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w800,
              color: palette.inkPrimary,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: CategoryMeta.items.where((c) => c.key != 'all').map((c) {
              final selected = _category == c.key;
              return ChoiceChip(
                label: Text(c.label),
                selected: selected,
                selectedColor: palette.accentSoft,
                labelStyle: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: selected ? palette.accent : palette.inkSecondary,
                ),
                onSelected: _importing
                    ? null
                    : (_) => setState(() => _category = c.key),
              );
            }).toList(),
          ),
          const SizedBox(height: 16),

          Text(
            '英文正文（空行分段）',
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w800,
              color: palette.inkPrimary,
            ),
          ),
          const SizedBox(height: 6),
          TextField(
            key: const Key('import_body_field'),
            controller: _bodyCtrl,
            enabled: !_importing,
            minLines: 7,
            maxLines: 14,
            decoration: const InputDecoration(
              hintText: '粘贴任意英文文章正文，按空行自动切分段落…',
              alignLabelWithHint: true,
            ),
          ),
          const SizedBox(height: 14),

          if (_preview != null)
            Container(
              key: const Key('import_readability_preview'),
              padding: const EdgeInsets.all(13),
              decoration: BoxDecoration(
                color: palette.surface,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: palette.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        '端侧实时可读性预评（0ms）',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                          color: palette.inkPrimary,
                        ),
                      ),
                      const Spacer(),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: DifficultyMeta.byCode(
                            _preview!.suggestedCefr,
                          ).color.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          '基线 ${_preview!.suggestedCefr}',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w800,
                            color: DifficultyMeta.byCode(
                              _preview!.suggestedCefr,
                            ).color,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '${_preview!.wordCount} 词 · 预计 ${_preview!.estimatedMinutes} 分钟 · ${_preview!.rationale}',
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.45,
                      color: palette.inkSecondary,
                    ),
                  ),
                ],
              ),
            ),

          const SizedBox(height: 20),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              key: const Key('import_submit_btn'),
              onPressed: _importing ? null : _submitImport,
              icon: _importing
                  ? const SizedBox(
                      width: 17,
                      height: 17,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.auto_awesome_rounded, size: 18),
              label: Text(
                _importing ? '正在调用 GLM 生成摘要、分级与测验…' : '导入并生成摘要、CEFR 分级与 3 题测验',
                style: const TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              style: FilledButton.styleFrom(
                backgroundColor: palette.accent,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
