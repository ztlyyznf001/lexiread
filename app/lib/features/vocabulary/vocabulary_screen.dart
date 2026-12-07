import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/db/models.dart';
import '../../core/widgets/interactive_hero_route.dart';
import '../reader/reader_screen.dart';

/// Vocabulary Notebook Screen:
/// - Browse all offline-collected words with IPA, definitions, and exact source quote
/// - Swipe-to-delete (soft tombstone) with instant Undo
/// - Jump directly back to the exact paragraph & highlighted word inside the source article
class VocabularyScreen extends ConsumerStatefulWidget {
  const VocabularyScreen({super.key});

  @override
  ConsumerState<VocabularyScreen> createState() => _VocabularyScreenState();
}

class _VocabularyScreenState extends ConsumerState<VocabularyScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(vocabularyProvider.notifier).load();
    });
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

  @override
  Widget build(BuildContext context) {
    final vocab = ref.watch(vocabularyProvider);
    final prefs = ref.watch(readerPreferencesProvider);
    final palette = LexiPalette.ofMode(prefs.themeMode);

    return Scaffold(
      backgroundColor: palette.background,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            // Header
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 18, 12),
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
                          '共收藏 ${vocab.items.length} 个词条 · 点击「跳回原文」精准定位出处',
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

            Expanded(
              child: vocab.isLoading
                  ? Center(
                      child: CircularProgressIndicator(color: palette.accent),
                    )
                  : vocab.items.isEmpty
                  ? _EmptyVocabState(palette: palette)
                  : ListView.separated(
                      key: const Key('vocab_list_view'),
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 30),
                      physics: const BouncingScrollPhysics(),
                      itemCount: vocab.items.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 12),
                      itemBuilder: (context, index) {
                        final item = vocab.items[index];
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
                  spacing: 8,
                  runSpacing: 4,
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
              '在阅读文章时长按任意英文单词，即可查看离线释义并收藏到这里。',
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
