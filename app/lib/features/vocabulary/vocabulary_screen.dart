import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/db/models.dart';
import '../../core/widgets/interactive_hero_route.dart';
import '../reader/reader_screen.dart';
import 'vocab_flashcard_screen.dart';

enum _VocabFilter { all, due, mastered }

/// Vocabulary Notebook Screen:
/// - SM-2 Spaced Repetition Flashcard CTA ("今日待复习 N 词 · 开始闪卡")
/// - Instant keyword search + mastery filter chips (`全部` / `待复习` / `已掌握`)
/// - Offline-collected words & phrases with IPA, definitions, SM-2 status & source quote
/// - Swipe-to-delete (soft tombstone) with Undo & jump-back to exact paragraph in Reader
class VocabularyScreen extends ConsumerStatefulWidget {
  const VocabularyScreen({super.key});

  @override
  ConsumerState<VocabularyScreen> createState() => _VocabularyScreenState();
}

class _VocabularyScreenState extends ConsumerState<VocabularyScreen> {
  final _searchCtrl = TextEditingController();
  String _query = '';
  _VocabFilter _filter = _VocabFilter.all;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(vocabularyProvider.notifier).load();
    });
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _openFlashcards({bool onlyDue = true}) async {
    HapticFeedback.lightImpact();
    await Navigator.of(context).push(
      InteractiveHeroPageRoute(
        useSlideTransition: true,
        builder: (_) => VocabFlashcardScreen(onlyDue: onlyDue),
      ),
    );
    if (mounted) {
      await ref.read(vocabularyProvider.notifier).load();
    }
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
    if (mounted) {
      await ref.read(vocabularyProvider.notifier).load();
    }
  }

  Future<void> _deleteWithUndo(VocabularyEntry entry) async {
    HapticFeedback.mediumImpact();
    await ref.read(vocabularyProvider.notifier).deleteWord(entry);
    if (!mounted) return;
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('已移除生词 “${entry.word}”'),
        action: SnackBarAction(
          label: '撤销',
          textColor: Colors.amberAccent,
          onPressed: () {
            ref.read(vocabularyProvider.notifier).restoreWord(entry.id);
          },
        ),
      ),
    );
  }

  List<VocabularyEntry> _filteredItems(List<VocabularyEntry> items) {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final q = _query.trim().toLowerCase();
    return items
        .where((e) {
          switch (_filter) {
            case _VocabFilter.all:
              break;
            case _VocabFilter.due:
              if (!e.isDueForReview(nowMs)) return false;
            case _VocabFilter.mastered:
              if (!e.isMastered) return false;
          }
          if (q.isEmpty) return true;
          return e.word.toLowerCase().contains(q) ||
              e.meaningZh.toLowerCase().contains(q) ||
              e.meaningEn.toLowerCase().contains(q) ||
              e.articleTitle.toLowerCase().contains(q);
        })
        .toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final vocab = ref.watch(vocabularyProvider);
    final prefs = ref.watch(readerPreferencesProvider);
    final palette = LexiPalette.of(context, prefs.themeMode);
    final filtered = _filteredItems(vocab.items);
    final dueCount = vocab.dueCount;
    final masteredCount = vocab.masteredCount;

    return Scaffold(
      backgroundColor: palette.background,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            // Header
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 18, 10),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '生词本',
                          style: TextStyle(
                            fontSize: 25,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.6,
                            color: palette.inkPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '共收藏 ${vocab.items.length} 个词条 · SM-2 记忆曲线与原句定位',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: palette.inkMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: palette.accentSoft,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      '${vocab.items.length} 词',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: palette.accent,
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // SM-2 Flashcard Review CTA Banner + Search & Filter Chips
            if (vocab.items.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [
                        palette.accentSoft,
                        palette.accentSoft.withValues(alpha: 0.45),
                      ],
                    ),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: palette.accent.withValues(alpha: 0.28),
                    ),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: palette.accent,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(
                          Icons.style_rounded,
                          color: Colors.white,
                          size: 20,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              dueCount > 0 ? '今日待复习 $dueCount 词' : '今日复习任务已完成',
                              style: TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w800,
                                color: palette.inkPrimary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '已掌握 $masteredCount 词 · 3D 闪卡间隔复习',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: palette.inkSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        key: const Key('vocab_start_flashcard_btn'),
                        onPressed: () => _openFlashcards(onlyDue: dueCount > 0),
                        style: FilledButton.styleFrom(
                          backgroundColor: palette.accent,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 13,
                            vertical: 9,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(11),
                          ),
                        ),
                        child: Text(
                          dueCount > 0 ? '开始闪卡' : '自由巩固',
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: SizedBox(
                        height: 38,
                        child: TextField(
                          key: const Key('vocab_search_input'),
                          controller: _searchCtrl,
                          onChanged: (val) => setState(() => _query = val),
                          style: TextStyle(
                            fontSize: 13,
                            color: palette.inkPrimary,
                          ),
                          decoration: InputDecoration(
                            hintText: '搜索生词、短语或释义…',
                            hintStyle: TextStyle(
                              fontSize: 12.5,
                              color: palette.inkMuted,
                            ),
                            prefixIcon: Icon(
                              Icons.search_rounded,
                              size: 18,
                              color: palette.inkMuted,
                            ),
                            suffixIcon: _query.isEmpty
                                ? null
                                : GestureDetector(
                                    onTap: () {
                                      _searchCtrl.clear();
                                      setState(() => _query = '');
                                    },
                                    child: Icon(
                                      Icons.close_rounded,
                                      size: 16,
                                      color: palette.inkMuted,
                                    ),
                                  ),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 0,
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide(color: palette.border),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide(color: palette.border),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Row(
                  children: [
                    _FilterPill(
                      key: const Key('vocab_filter_all'),
                      label: '全部 (${vocab.items.length})',
                      selected: _filter == _VocabFilter.all,
                      palette: palette,
                      onTap: () => setState(() => _filter = _VocabFilter.all),
                    ),
                    const SizedBox(width: 8),
                    _FilterPill(
                      key: const Key('vocab_filter_due'),
                      label: '待复习 ($dueCount)',
                      selected: _filter == _VocabFilter.due,
                      palette: palette,
                      onTap: () => setState(() => _filter = _VocabFilter.due),
                    ),
                    const SizedBox(width: 8),
                    _FilterPill(
                      key: const Key('vocab_filter_mastered'),
                      label: '已掌握 ($masteredCount)',
                      selected: _filter == _VocabFilter.mastered,
                      palette: palette,
                      onTap: () =>
                          setState(() => _filter = _VocabFilter.mastered),
                    ),
                  ],
                ),
              ),
            ],

            Expanded(
              child: vocab.isLoading
                  ? Center(
                      child: CircularProgressIndicator(color: palette.accent),
                    )
                  : vocab.items.isEmpty
                  ? _EmptyVocabState(palette: palette)
                  : filtered.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(28),
                        child: Text(
                          '当前筛选条件下暂无匹配生词',
                          style: TextStyle(
                            fontSize: 13.5,
                            color: palette.inkMuted,
                          ),
                        ),
                      ),
                    )
                  : ListView.separated(
                      key: const Key('vocab_list_view'),
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 30),
                      physics: const BouncingScrollPhysics(),
                      itemCount: filtered.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 12),
                      itemBuilder: (context, index) {
                        final item = filtered[index];
                        return Dismissible(
                          key: ValueKey(item.id),
                          direction: DismissDirection.endToStart,
                          onDismissed: (_) => _deleteWithUndo(item),
                          background: Container(
                            alignment: Alignment.centerRight,
                            padding: const EdgeInsets.only(right: 22),
                            decoration: BoxDecoration(
                              color: palette.danger,
                              borderRadius: BorderRadius.circular(18),
                            ),
                            child: const Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.delete_outline_rounded,
                                  color: Colors.white,
                                ),
                                SizedBox(height: 2),
                                Text(
                                  '删除',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          child: _VocabCard(
                            entry: item,
                            palette: palette,
                            onSpeak: () {
                              HapticFeedback.selectionClick();
                              ref
                                  .read(offlineTtsServiceProvider)
                                  .speakWord(item.word);
                            },
                            onJumpSource: () => _jumpToSource(item),
                            onDelete: () => _deleteWithUndo(item),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FilterPill extends StatelessWidget {
  const _FilterPill({
    super.key,
    required this.label,
    required this.selected,
    required this.palette,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final LexiPalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? palette.accent : palette.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: selected ? palette.accent : palette.border),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: selected ? Colors.white : palette.inkSecondary,
          ),
        ),
      ),
    );
  }
}

class _VocabCard extends StatelessWidget {
  const _VocabCard({
    required this.entry,
    required this.palette,
    required this.onSpeak,
    required this.onJumpSource,
    required this.onDelete,
  });

  final VocabularyEntry entry;
  final LexiPalette palette;
  final VoidCallback onSpeak;
  final VoidCallback onJumpSource;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final (statusLabel, statusColor) = entry.isMastered
        ? ('已掌握 · ${entry.intervalDays}天', palette.success)
        : entry.reviewCount == 0
        ? ('新词待学', palette.warning)
        : entry.isDueForReview(nowMs)
        ? ('今日待复习', palette.accent)
        : ('学习中 · ${entry.intervalDays}天', palette.inkMuted);

    return Container(
      key: Key('vocab_card_${entry.wordNormalized}'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 7,
                  runSpacing: 5,
                  children: [
                    Text(
                      entry.word,
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.3,
                        color: palette.inkPrimary,
                      ),
                    ),
                    if (entry.phonetic.isNotEmpty)
                      Text(
                        entry.phonetic,
                        style: TextStyle(
                          fontSize: 13,
                          color: palette.inkMuted,
                          fontFamily: 'Courier',
                        ),
                      ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: palette.accentSoft,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        entry.partOfSpeech,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: palette.accent,
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: statusColor.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        statusLabel,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          color: statusColor,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                key: Key('vocab_speak_${entry.wordNormalized}'),
                tooltip: '离线发音',
                visualDensity: VisualDensity.compact,
                onPressed: onSpeak,
                icon: Icon(
                  Icons.volume_up_rounded,
                  size: 19,
                  color: palette.accent,
                ),
              ),
              IconButton(
                key: Key('vocab_delete_${entry.wordNormalized}'),
                tooltip: '删除生词',
                visualDensity: VisualDensity.compact,
                onPressed: onDelete,
                icon: Icon(
                  Icons.delete_outline_rounded,
                  size: 19,
                  color: palette.inkMuted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            entry.meaningZh,
            style: TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
              color: palette.inkPrimary,
            ),
          ),
          if (entry.meaningEn.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              entry.meaningEn,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.4,
                color: palette.inkSecondary,
              ),
            ),
          ],
          const SizedBox(height: 10),
          // Source excerpt block
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(11),
            decoration: BoxDecoration(
              color: palette.background,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: palette.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '“${entry.contextSentence}”',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.45,
                    fontStyle: FontStyle.italic,
                    color: palette.inkSecondary,
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Icon(
                      Icons.article_outlined,
                      size: 14,
                      color: palette.inkMuted,
                    ),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        '${entry.articleTitle.isNotEmpty ? entry.articleTitle : entry.articleId} · 第 ${entry.paragraphIndex + 1} 段',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: palette.inkMuted,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    GestureDetector(
                      key: Key('vocab_jump_${entry.wordNormalized}'),
                      onTap: onJumpSource,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: palette.accent,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '跳回原文',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            SizedBox(width: 3),
                            Icon(
                              Icons.arrow_forward_rounded,
                              size: 13,
                              color: Colors.white,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyVocabState extends StatelessWidget {
  const _EmptyVocabState({required this.palette});

  final LexiPalette palette;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: palette.accentSoft,
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.bookmark_border_rounded,
                size: 32,
                color: palette.accent,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              '生词本还没有词条',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: palette.inkPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '在阅读文章时长按任意英文单词或短语，即可查看离线释义并加入 SM-2 闪卡复习队列。',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13.5,
                height: 1.5,
                color: palette.inkSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
