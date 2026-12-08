import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/db/models.dart';
import '../../core/widgets/interactive_hero_route.dart';
import '../reader/reader_screen.dart';
import 'sm2_scheduler.dart';

/// Offline-first 3D Spaced Repetition (SM-2) Flashcard Review Screen:
/// - Smooth Y-axis 3D perspective card flip (`Matrix4` perspective `0.0012`)
/// - Offline native TTS pronunciation on front & back
/// - Exact SM-2 next-interval preview on all 4 recall rating buttons
/// - Tracks `vocab_review` telemetry & persists updated intervals to SQLite v5 + sync outbox
class VocabFlashcardScreen extends ConsumerStatefulWidget {
  const VocabFlashcardScreen({super.key, this.onlyDue = true});

  final bool onlyDue;

  @override
  ConsumerState<VocabFlashcardScreen> createState() =>
      _VocabFlashcardScreenState();
}

class _VocabFlashcardScreenState extends ConsumerState<VocabFlashcardScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _flipCtrl;
  late List<VocabularyEntry> _queue;
  bool _isFreePractice = false;
  int _currentIndex = 0;
  bool _isRevealed = false;
  int _reviewedCount = 0;
  int _rememberedCount = 0;
  DateTime _cardShownAt = DateTime.now();

  @override
  void initState() {
    super.initState();
    _flipCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
    );
    _initQueue();
  }

  void _initQueue() {
    final vocab = ref.read(vocabularyProvider);
    final due = vocab.dueItems;
    if (widget.onlyDue && due.isNotEmpty) {
      _queue = List<VocabularyEntry>.from(due);
      _isFreePractice = false;
    } else {
      _queue = List<VocabularyEntry>.from(vocab.items);
      _isFreePractice = true;
    }
    _currentIndex = 0;
    _isRevealed = false;
    _reviewedCount = 0;
    _rememberedCount = 0;
    _cardShownAt = DateTime.now();
    _flipCtrl.value = 0.0;
  }

  @override
  void dispose() {
    _flipCtrl.dispose();
    super.dispose();
  }

  void _toggleFlip() {
    HapticFeedback.selectionClick();
    if (_isRevealed) {
      _flipCtrl.reverse();
      setState(() => _isRevealed = false);
    } else {
      _flipCtrl.forward();
      setState(() => _isRevealed = true);
    }
  }

  Future<void> _submitRating(Sm2Rating rating) async {
    if (_currentIndex >= _queue.length) return;
    final entry = _queue[_currentIndex];
    final responseMs = DateTime.now()
        .difference(_cardShownAt)
        .inMilliseconds
        .clamp(200, 120000);

    HapticFeedback.lightImpact();
    await ref
        .read(vocabularyProvider.notifier)
        .recordReview(entry: entry, rating: rating, responseMs: responseMs);

    if (!mounted) return;
    setState(() {
      _reviewedCount += 1;
      if (rating != Sm2Rating.again) {
        _rememberedCount += 1;
      }
      _currentIndex += 1;
      _isRevealed = false;
      _cardShownAt = DateTime.now();
    });
    _flipCtrl.value = 0.0;
  }

  Future<void> _jumpToSource(VocabularyEntry entry) async {
    HapticFeedback.lightImpact();
    await Navigator.of(context).push(
      InteractiveHeroPageRoute(
        useSlideTransition: true,
        builder: (_) => ReaderScreen(
          articleId: entry.articleId,
          source: 'vocab_jump',
          highlightParagraphIndex: entry.paragraphIndex,
          highlightWord: entry.wordNormalized,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final prefs = ref.watch(readerPreferencesProvider);
    final palette = LexiPalette.of(context, prefs.themeMode);
    final isDone = _queue.isEmpty || _currentIndex >= _queue.length;
    final progress = _queue.isEmpty
        ? 1.0
        : (_currentIndex / _queue.length).clamp(0.0, 1.0);

    return Scaffold(
      backgroundColor: palette.background,
      body: SafeArea(
        child: Column(
          children: [
            // Top bar
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
              child: Row(
                children: [
                  IconButton(
                    key: const Key('flashcard_back_btn'),
                    onPressed: () => Navigator.of(context).pop(),
                    icon: Icon(Icons.close_rounded, color: palette.inkPrimary),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              'SM-2 闪卡复习',
                              style: TextStyle(
                                fontSize: 16.5,
                                fontWeight: FontWeight.w800,
                                color: palette.inkPrimary,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: palette.accentSoft,
                                borderRadius: BorderRadius.circular(7),
                              ),
                              child: Text(
                                _isFreePractice ? '自由巩固' : '今日到期',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: palette.accent,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: LinearProgressIndicator(
                            value: isDone ? 1.0 : progress,
                            minHeight: 5,
                            backgroundColor: palette.surfaceElevated,
                            valueColor: AlwaysStoppedAnimation<Color>(
                              isDone ? palette.success : palette.accent,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    isDone
                        ? '${_queue.length}/${_queue.length}'
                        : '${_currentIndex + 1}/${_queue.length}',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w800,
                      color: palette.inkMuted,
                    ),
                  ),
                ],
              ),
            ),

            // Body
            Expanded(
              child: isDone
                  ? _buildSummaryView(palette)
                  : _buildCardStage(palette, _queue[_currentIndex]),
            ),

            // Bottom action bar
            if (!isDone) _buildBottomActions(palette, _queue[_currentIndex]),
          ],
        ),
      ),
    );
  }

  Widget _buildCardStage(LexiPalette palette, VocabularyEntry entry) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
      child: Center(
        child: GestureDetector(
          key: const Key('flashcard_card'),
          onTap: _toggleFlip,
          child: AnimatedBuilder(
            animation: _flipCtrl,
            builder: (context, _) {
              final angle = _flipCtrl.value * math.pi;
              final showBack = angle >= (math.pi / 2);
              final transform = Matrix4.identity()
                ..setEntry(3, 2, 0.0012)
                ..rotateY(angle);
              return Transform(
                alignment: Alignment.center,
                transform: transform,
                child: showBack
                    ? Transform(
                        alignment: Alignment.center,
                        transform: Matrix4.identity()..rotateY(math.pi),
                        child: _buildBackFace(palette, entry),
                      )
                    : _buildFrontFace(palette, entry),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildFrontFace(LexiPalette palette, VocabularyEntry entry) {
    final badgeLabel = entry.reviewCount == 0
        ? '新词'
        : entry.isMastered
        ? '已掌握 · ${entry.intervalDays}天'
        : '复习第 ${entry.reviewCount + 1} 次';

    return Container(
      width: double.infinity,
      constraints: const BoxConstraints(maxHeight: 460),
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: palette.border),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 22,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: palette.accentSoft,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  badgeLabel,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: palette.accent,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: palette.surfaceElevated,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  entry.partOfSpeech,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: palette.inkSecondary,
                  ),
                ),
              ),
              const Spacer(),
              IconButton(
                key: const Key('flashcard_speak_btn'),
                tooltip: '离线发音',
                onPressed: () {
                  HapticFeedback.selectionClick();
                  ref.read(offlineTtsServiceProvider).speakWord(entry.word);
                },
                icon: Icon(Icons.volume_up_rounded, color: palette.accent),
              ),
            ],
          ),
          const Spacer(),
          Center(
            child: Column(
              children: [
                Text(
                  entry.word,
                  key: const Key('flashcard_front_word'),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 32,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.6,
                    color: palette.inkPrimary,
                  ),
                ),
                if (entry.phonetic.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    entry.phonetic,
                    style: TextStyle(
                      fontSize: 15,
                      color: palette.inkMuted,
                      fontFamily: 'Courier',
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 22),
          if (entry.contextSentence.isNotEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: palette.background,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: palette.border),
              ),
              child: _HighlightedSentence(
                sentence: entry.contextSentence,
                target: entry.word,
                palette: palette,
              ),
            ),
          const Spacer(),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.touch_app_rounded, size: 15, color: palette.inkMuted),
              const SizedBox(width: 6),
              Text(
                '点击卡片翻转查看中英释义',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: palette.inkMuted,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildBackFace(LexiPalette palette, VocabularyEntry entry) {
    return Container(
      width: double.infinity,
      constraints: const BoxConstraints(maxHeight: 460),
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: palette.accent.withValues(alpha: 0.45)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.07),
            blurRadius: 22,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.word,
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          color: palette.inkPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${entry.phonetic}  ·  ${entry.partOfSpeech}',
                        style: TextStyle(
                          fontSize: 13,
                          color: palette.inkMuted,
                          fontFamily: 'Courier',
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: () {
                    HapticFeedback.selectionClick();
                    ref
                        .read(offlineTtsServiceProvider)
                        .speakSentence(entry.contextSentence);
                  },
                  tooltip: '朗读原文例句',
                  icon: Icon(
                    Icons.record_voice_over_rounded,
                    color: palette.accent,
                  ),
                ),
              ],
            ),
            Divider(height: 22, color: palette.border),
            Text(
              entry.meaningZh,
              key: const Key('flashcard_back_meaning'),
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                height: 1.4,
                color: palette.inkPrimary,
              ),
            ),
            if (entry.meaningEn.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                entry.meaningEn,
                style: TextStyle(
                  fontSize: 14,
                  height: 1.5,
                  color: palette.inkSecondary,
                ),
              ),
            ],
            const SizedBox(height: 14),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(13),
              decoration: BoxDecoration(
                color: palette.background,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: palette.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '原文语境',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: palette.inkMuted,
                    ),
                  ),
                  const SizedBox(height: 5),
                  _HighlightedSentence(
                    sentence: entry.contextSentence,
                    target: entry.word,
                    palette: palette,
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${entry.articleTitle.isNotEmpty ? entry.articleTitle : entry.articleId} · 第 ${entry.paragraphIndex + 1} 段',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: palette.inkMuted,
                          ),
                        ),
                      ),
                      GestureDetector(
                        key: const Key('flashcard_jump_source_btn'),
                        onTap: () => _jumpToSource(entry),
                        child: Text(
                          '跳回原文 →',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: palette.accent,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (entry.exampleSentence.isNotEmpty &&
                entry.exampleSentence != entry.contextSentence) ...[
              const SizedBox(height: 10),
              Text(
                '词典例句：${entry.exampleSentence}',
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.45,
                  color: palette.inkSecondary,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildBottomActions(LexiPalette palette, VocabularyEntry entry) {
    if (!_isRevealed) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
        child: SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            key: const Key('flashcard_reveal_btn'),
            onPressed: _toggleFlip,
            icon: const Icon(Icons.flip_rounded, size: 19),
            label: const Text(
              '显示释义与语境',
              style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700),
            ),
            style: FilledButton.styleFrom(
              backgroundColor: palette.accent,
              padding: const EdgeInsets.symmetric(vertical: 15),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
          ),
        ),
      );
    }

    final now = DateTime.now();
    final ratings = [
      (Sm2Rating.again, palette.danger, 'flashcard_rate_again'),
      (Sm2Rating.hard, palette.warning, 'flashcard_rate_hard'),
      (Sm2Rating.good, palette.accent, 'flashcard_rate_good'),
      (Sm2Rating.easy, palette.success, 'flashcard_rate_easy'),
    ];

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
      child: Row(
        children: [
          for (int i = 0; i < ratings.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            Expanded(
              child: _RatingButton(
                key: Key(ratings[i].$3),
                label: ratings[i].$1.label,
                intervalHint: Sm2Scheduler.schedule(
                  easeFactor: entry.easeFactor,
                  intervalDays: entry.intervalDays,
                  reviewCount: entry.reviewCount,
                  rating: ratings[i].$1,
                  now: now,
                ).intervalLabel,
                color: ratings[i].$2,
                palette: palette,
                onTap: () => _submitRating(ratings[i].$1),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSummaryView(LexiPalette palette) {
    final vocab = ref.watch(vocabularyProvider);
    final recallPct = _reviewedCount == 0
        ? 100
        : ((_rememberedCount / _reviewedCount) * 100).round();

    return Center(
      key: const Key('flashcard_done_view'),
      child: Padding(
        padding: const EdgeInsets.all(26),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: palette.surface,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: palette.border),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: palette.success.withValues(alpha: 0.14),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.verified_rounded,
                  size: 34,
                  color: palette.success,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                _reviewedCount > 0 ? '本轮 SM-2 闪卡复习完成' : '暂无可复习生词',
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  color: palette.inkPrimary,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                _reviewedCount > 0
                    ? '艾宾浩斯遗忘曲线已自动更新下次复习间隔并写入离线队列。'
                    : '在文章中长按任意英文单词即可收藏至生词本。',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.5,
                  color: palette.inkSecondary,
                ),
              ),
              const SizedBox(height: 20),
              Row(
                children: [
                  Expanded(
                    child: _summaryStat(
                      palette,
                      '$_reviewedCount',
                      '本轮复习',
                      palette.accent,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _summaryStat(
                      palette,
                      '$recallPct%',
                      '记忆保持率',
                      palette.success,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _summaryStat(
                      palette,
                      '${vocab.masteredCount}',
                      '已掌握词条',
                      palette.warning,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 22),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  key: const Key('flashcard_done_back_btn'),
                  onPressed: () => Navigator.of(context).pop(),
                  style: FilledButton.styleFrom(
                    backgroundColor: palette.accent,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  child: const Text(
                    '返回生词本',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                  ),
                ),
              ),
              if (vocab.items.isNotEmpty) ...[
                const SizedBox(height: 10),
                TextButton(
                  onPressed: () {
                    setState(() {
                      _queue = List<VocabularyEntry>.from(vocab.items);
                      _isFreePractice = true;
                      _currentIndex = 0;
                      _isRevealed = false;
                      _reviewedCount = 0;
                      _rememberedCount = 0;
                      _cardShownAt = DateTime.now();
                      _flipCtrl.value = 0.0;
                    });
                  },
                  child: Text(
                    '再巩固一轮（共 ${vocab.items.length} 词）',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: palette.accent,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _summaryStat(
    LexiPalette palette,
    String value,
    String label,
    Color color,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
      decoration: BoxDecoration(
        color: palette.background,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: palette.border),
      ),
      child: Column(
        children: [
          Text(
            value,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w800,
              color: color,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            label,
            style: TextStyle(fontSize: 11.5, color: palette.inkMuted),
          ),
        ],
      ),
    );
  }
}

class _RatingButton extends StatelessWidget {
  const _RatingButton({
    super.key,
    required this.label,
    required this.intervalHint,
    required this.color,
    required this.palette,
    required this.onTap,
  });

  final String label;
  final String intervalHint;
  final Color color;
  final LexiPalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: color.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: color.withValues(alpha: 0.35)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                  color: color,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                intervalHint,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: palette.inkSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HighlightedSentence extends StatelessWidget {
  const _HighlightedSentence({
    required this.sentence,
    required this.target,
    required this.palette,
  });

  final String sentence;
  final String target;
  final LexiPalette palette;

  @override
  Widget build(BuildContext context) {
    final lowerSentence = sentence.toLowerCase();
    final lowerTarget = target.trim().toLowerCase();
    final idx = lowerTarget.isEmpty ? -1 : lowerSentence.indexOf(lowerTarget);
    if (idx < 0) {
      return Text(
        '“$sentence”',
        style: TextStyle(
          fontSize: 13.5,
          height: 1.5,
          fontStyle: FontStyle.italic,
          color: palette.inkSecondary,
        ),
      );
    }

    final before = sentence.substring(0, idx);
    final match = sentence.substring(idx, idx + lowerTarget.length);
    final after = sentence.substring(idx + lowerTarget.length);

    return Text.rich(
      TextSpan(
        style: TextStyle(
          fontSize: 13.5,
          height: 1.5,
          fontStyle: FontStyle.italic,
          color: palette.inkSecondary,
        ),
        children: [
          TextSpan(text: '“$before'),
          TextSpan(
            text: match,
            style: TextStyle(
              fontWeight: FontWeight.w800,
              fontStyle: FontStyle.normal,
              color: palette.accent,
              backgroundColor: palette.accentSoft,
            ),
          ),
          TextSpan(text: '$after”'),
        ],
      ),
    );
  }
}
