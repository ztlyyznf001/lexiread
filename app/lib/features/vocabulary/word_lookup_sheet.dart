import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/theme.dart';
import '../../core/widgets/progress_widgets.dart';
import 'dictionary_service.dart';

/// Editorial word definition bottom sheet invoked on long-pressing any English word.
class WordLookupSheet extends StatefulWidget {
  const WordLookupSheet({
    super.key,
    required this.rawWord,
    required this.lookupResult,
    required this.contextSentence,
    required this.initiallyCollected,
    required this.palette,
    required this.onToggleCollect,
    this.onSpeakWord,
    this.onSpeakSentence,
  });

  final String rawWord;
  final DictionaryLookupResult lookupResult;
  final String contextSentence;
  final bool initiallyCollected;
  final LexiPalette palette;
  final Future<bool> Function(bool nextCollected) onToggleCollect;
  final VoidCallback? onSpeakWord;
  final VoidCallback? onSpeakSentence;

  static Future<void> show(
    BuildContext context, {
    required String rawWord,
    required DictionaryLookupResult lookupResult,
    required String contextSentence,
    required bool initiallyCollected,
    required LexiPalette palette,
    required Future<bool> Function(bool nextCollected) onToggleCollect,
    VoidCallback? onSpeakWord,
    VoidCallback? onSpeakSentence,
  }) {
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => WordLookupSheet(
        rawWord: rawWord,
        lookupResult: lookupResult,
        contextSentence: contextSentence,
        initiallyCollected: initiallyCollected,
        palette: palette,
        onToggleCollect: onToggleCollect,
        onSpeakWord: onSpeakWord,
        onSpeakSentence: onSpeakSentence,
      ),
    );
  }

  @override
  State<WordLookupSheet> createState() => _WordLookupSheetState();
}

class _WordLookupSheetState extends State<WordLookupSheet> {
  late bool _collected;

  @override
  void initState() {
    super.initState();
    _collected = widget.initiallyCollected;
  }

  Future<void> _toggle() async {
    final target = !_collected;
    setState(() => _collected = target);
    final confirmed = await widget.onToggleCollect(target);
    if (mounted && confirmed != _collected) {
      setState(() => _collected = confirmed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final entry = widget.lookupResult.entry;
    final showLemma =
        widget.lookupResult.isFromBundledDict &&
        widget.lookupResult.matchedLemma !=
            DictionaryService.normalizeWord(widget.rawWord);

    return Container(
      padding: const EdgeInsets.fromLTRB(22, 12, 22, 26),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
        border: Border(top: BorderSide(color: p.border)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: p.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 16),

            // Word header + phonetics + source tag
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 8,
                        children: [
                          Text(
                            widget.rawWord,
                            key: const Key('lookup_word_title'),
                            style: TextStyle(
                              fontSize: 26,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.5,
                              color: p.inkPrimary,
                            ),
                          ),
                          if (widget.onSpeakWord != null)
                            InkWell(
                              key: const Key('lookup_speak_word_btn'),
                              onTap: () {
                                HapticFeedback.selectionClick();
                                widget.onSpeakWord?.call();
                              },
                              borderRadius: BorderRadius.circular(18),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 9,
                                  vertical: 5,
                                ),
                                decoration: BoxDecoration(
                                  color: p.accentSoft,
                                  borderRadius: BorderRadius.circular(18),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.volume_up_rounded,
                                      size: 15,
                                      color: p.accent,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      '离线发音',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                        color: p.accent,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          if (showLemma)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: p.surfaceElevated,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                '原形: ${widget.lookupResult.matchedLemma}',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: p.inkSecondary,
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Text(
                            entry.phonetic,
                            style: TextStyle(
                              fontSize: 14,
                              color: p.inkMuted,
                              fontFamily: 'Courier',
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: p.accentSoft,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              entry.partOfSpeech,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: p.accent,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: p.success.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    widget.lookupResult.isFromBundledDict ? '离线词典' : '语境兜底',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: p.success,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),

            // Chinese & English definitions
            Text(
              entry.meaningZh,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                height: 1.4,
                color: p.inkPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              entry.meaningEn,
              style: TextStyle(
                fontSize: 14,
                height: 1.5,
                color: p.inkSecondary,
              ),
            ),
            const SizedBox(height: 14),

            // Context excerpt box
            if (widget.contextSentence.isNotEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(13),
                decoration: BoxDecoration(
                  color: p.background,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: p.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          '原文例句',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.5,
                            color: p.inkMuted,
                          ),
                        ),
                        const Spacer(),
                        if (widget.onSpeakSentence != null)
                          GestureDetector(
                            key: const Key('lookup_speak_sentence_btn'),
                            onTap: () {
                              HapticFeedback.selectionClick();
                              widget.onSpeakSentence?.call();
                            },
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.record_voice_over_rounded,
                                  size: 13.5,
                                  color: p.accent,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  '朗读例句',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: p.accent,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      widget.contextSentence,
                      style: TextStyle(
                        fontSize: 13.5,
                        height: 1.5,
                        color: p.inkPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 18),

            // Micro-interaction #4: Elastic Bounce Collect Button
            SizedBox(
              width: double.infinity,
              child: BounceBookmarkButton(
                key: const Key('lookup_collect_button'),
                isCollected: _collected,
                activeColor: p.accent,
                inactiveColor: p.accent,
                label: _collected ? '已收藏到生词本（点击取消）' : '收藏到生词本',
                onToggle: _toggle,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
