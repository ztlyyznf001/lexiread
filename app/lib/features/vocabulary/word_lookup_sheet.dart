import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/theme.dart';
import '../../core/ai/ai_models.dart';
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
    this.onRequestAiExplain,
  });

  final String rawWord;
  final DictionaryLookupResult lookupResult;
  final String contextSentence;
  final bool initiallyCollected;
  final LexiPalette palette;
  final Future<bool> Function(bool nextCollected) onToggleCollect;
  final VoidCallback? onSpeakWord;
  final VoidCallback? onSpeakSentence;
  final Future<AiWordExplanation> Function({bool forceRefresh})?
  onRequestAiExplain;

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
    Future<AiWordExplanation> Function({bool forceRefresh})? onRequestAiExplain,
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
        onRequestAiExplain: onRequestAiExplain,
      ),
    );
  }

  @override
  State<WordLookupSheet> createState() => _WordLookupSheetState();
}

class _WordLookupSheetState extends State<WordLookupSheet> {
  late bool _collected;
  AiWordExplanation? _aiExplanation;
  bool _aiLoading = false;

  @override
  void initState() {
    super.initState();
    _collected = widget.initiallyCollected;
  }

  Future<void> _fetchAiExplanation({bool forceRefresh = false}) async {
    final fn = widget.onRequestAiExplain;
    if (fn == null || _aiLoading) return;
    HapticFeedback.selectionClick();
    setState(() => _aiLoading = true);
    try {
      final result = await fn(forceRefresh: forceRefresh);
      if (mounted) {
        setState(() {
          _aiExplanation = result;
          _aiLoading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _aiLoading = false);
    }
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
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.85,
      ),
      padding: const EdgeInsets.fromLTRB(22, 12, 22, 26),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
        border: Border(top: BorderSide(color: p.border)),
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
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
              const SizedBox(height: 12),

              // GLM Contextual Deep Dive Card (On-Demand + SQLite Cached)
              if (widget.onRequestAiExplain != null) ...[
                _buildAiExplainSection(p),
                const SizedBox(height: 14),
              ] else
                const SizedBox(height: 6),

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
      ),
    );
  }

  Widget _buildAiExplainSection(LexiPalette p) {
    if (_aiExplanation == null && !_aiLoading) {
      return SizedBox(
        width: double.infinity,
        child: OutlinedButton.icon(
          key: const Key('lookup_ai_explain_btn'),
          onPressed: () => _fetchAiExplanation(),
          icon: Icon(Icons.auto_awesome_rounded, size: 16, color: p.accent),
          label: Text(
            'GLM 结合原文语境精讲（缓存后 0ms 离线复用）',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: p.accent,
            ),
          ),
          style: OutlinedButton.styleFrom(
            side: BorderSide(color: p.accent.withValues(alpha: 0.45)),
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        ),
      );
    }

    if (_aiLoading) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(13),
        decoration: BoxDecoration(
          color: p.accentSoft.withValues(alpha: 0.65),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: p.accent.withValues(alpha: 0.25)),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2, color: p.accent),
            ),
            const SizedBox(width: 10),
            Text(
              'GLM 正在结合上下文分析词义与搭配…',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: p.inkPrimary,
              ),
            ),
          ],
        ),
      );
    }

    final ai = _aiExplanation!;
    return Container(
      key: const Key('lookup_ai_explain_card'),
      width: double.infinity,
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: p.accentSoft.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: p.accent.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.auto_awesome_rounded, size: 14, color: p.accent),
              const SizedBox(width: 5),
              Text(
                'GLM 语境精讲',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: p.accent,
                ),
              ),
              const Spacer(),
              Text(
                ai.fromCache
                    ? 'SQLite 缓存 · ${ai.latencyMs}ms'
                    : '${ai.source.label} · ${ai.latencyMs}ms',
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  color: p.inkMuted,
                ),
              ),
              const SizedBox(width: 4),
              GestureDetector(
                onTap: () => _fetchAiExplanation(forceRefresh: true),
                child: Icon(Icons.refresh_rounded, size: 14, color: p.inkMuted),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            ai.contextualMeaningZh,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: p.inkPrimary,
            ),
          ),
          if (ai.contextualMeaningEn.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              ai.contextualMeaningEn,
              style: TextStyle(fontSize: 12.5, color: p.inkSecondary),
            ),
          ],
          const SizedBox(height: 6),
          Text(
            '句法作用：${ai.grammarNote}',
            style: TextStyle(fontSize: 12, height: 1.45, color: p.inkSecondary),
          ),
          if (ai.collocations.isNotEmpty) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: ai.collocations
                  .map(
                    (c) => Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: p.surface,
                        borderRadius: BorderRadius.circular(7),
                        border: Border.all(color: p.border),
                      ),
                      child: Text(
                        c,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: p.inkPrimary,
                        ),
                      ),
                    ),
                  )
                  .toList(),
            ),
          ],
          const SizedBox(height: 6),
          Text(
            '记忆提示：${ai.memoryTip}',
            style: TextStyle(fontSize: 12, height: 1.42, color: p.inkMuted),
          ),
        ],
      ),
    );
  }
}
