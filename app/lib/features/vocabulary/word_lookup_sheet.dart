import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/theme.dart';
import '../../core/ai/ai_models.dart';
import '../../core/widgets/progress_widgets.dart';
import 'dictionary_service.dart';

/// Editorial word & multi-word phrase definition bottom sheet invoked on long-pressing any English word.
class WordLookupSheet extends StatefulWidget {
  const WordLookupSheet({
    super.key,
    required this.rawWord,
    required this.lookupResult,
    required this.contextSentence,
    required this.initiallyCollected,
    required this.palette,
    required this.onToggleCollect,
    this.phraseMatch,
    this.initiallyPhraseCollected = false,
    this.onToggleCollectTarget,
    this.onSpeakWord,
    this.onSpeakTarget,
    this.onSpeakSentence,
    this.onRequestAiExplain,
    this.onRequestAiExplainTarget,
  });

  final String rawWord;
  final DictionaryLookupResult lookupResult;
  final String contextSentence;
  final bool initiallyCollected;
  final LexiPalette palette;
  final Future<bool> Function(bool nextCollected) onToggleCollect;
  final DictionaryLookupResult? phraseMatch;
  final bool initiallyPhraseCollected;
  final Future<bool> Function(
    bool nextCollected,
    String targetWord,
    DictionaryLookupResult targetLookup,
  )?
  onToggleCollectTarget;
  final VoidCallback? onSpeakWord;
  final void Function(String targetWord)? onSpeakTarget;
  final VoidCallback? onSpeakSentence;
  final Future<AiWordExplanation> Function({bool forceRefresh})?
  onRequestAiExplain;
  final Future<AiWordExplanation> Function(
    String targetWord,
    DictionaryLookupResult targetLookup, {
    bool forceRefresh,
  })?
  onRequestAiExplainTarget;

  static Future<void> show(
    BuildContext context, {
    required String rawWord,
    required DictionaryLookupResult lookupResult,
    required String contextSentence,
    required bool initiallyCollected,
    required LexiPalette palette,
    required Future<bool> Function(bool nextCollected) onToggleCollect,
    DictionaryLookupResult? phraseMatch,
    bool initiallyPhraseCollected = false,
    Future<bool> Function(
      bool nextCollected,
      String targetWord,
      DictionaryLookupResult targetLookup,
    )?
    onToggleCollectTarget,
    VoidCallback? onSpeakWord,
    void Function(String targetWord)? onSpeakTarget,
    VoidCallback? onSpeakSentence,
    Future<AiWordExplanation> Function({bool forceRefresh})? onRequestAiExplain,
    Future<AiWordExplanation> Function(
      String targetWord,
      DictionaryLookupResult targetLookup, {
      bool forceRefresh,
    })?
    onRequestAiExplainTarget,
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
        phraseMatch: phraseMatch,
        initiallyPhraseCollected: initiallyPhraseCollected,
        onToggleCollectTarget: onToggleCollectTarget,
        onSpeakWord: onSpeakWord,
        onSpeakTarget: onSpeakTarget,
        onSpeakSentence: onSpeakSentence,
        onRequestAiExplain: onRequestAiExplain,
        onRequestAiExplainTarget: onRequestAiExplainTarget,
      ),
    );
  }

  @override
  State<WordLookupSheet> createState() => _WordLookupSheetState();
}

class _WordLookupSheetState extends State<WordLookupSheet> {
  late bool _wordCollected;
  late bool _phraseCollected;
  bool _showPhrase = false;
  AiWordExplanation? _aiExplanation;
  bool _aiLoading = false;

  @override
  void initState() {
    super.initState();
    _wordCollected = widget.initiallyCollected;
    _phraseCollected = widget.initiallyPhraseCollected;
  }

  String get _activeWord => _showPhrase && widget.phraseMatch != null
      ? widget.phraseMatch!.entry.word
      : widget.rawWord;

  DictionaryLookupResult get _activeLookup =>
      _showPhrase && widget.phraseMatch != null
      ? widget.phraseMatch!
      : widget.lookupResult;

  bool get _activeCollected => _showPhrase ? _phraseCollected : _wordCollected;

  void _switchMode(bool showPhrase) {
    if (_showPhrase == showPhrase) return;
    HapticFeedback.selectionClick();
    setState(() {
      _showPhrase = showPhrase;
      _aiExplanation = null;
      _aiLoading = false;
    });
  }

  Future<void> _fetchAiExplanation({bool forceRefresh = false}) async {
    if (_aiLoading) return;
    final targetFn = widget.onRequestAiExplainTarget;
    final legacyFn = widget.onRequestAiExplain;
    if (targetFn == null && legacyFn == null) return;
    HapticFeedback.selectionClick();
    setState(() => _aiLoading = true);
    try {
      final result = targetFn != null
          ? await targetFn(
              _activeWord,
              _activeLookup,
              forceRefresh: forceRefresh,
            )
          : await legacyFn!(forceRefresh: forceRefresh);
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
    final isPhraseMode = _showPhrase && widget.phraseMatch != null;
    final target = !_activeCollected;
    setState(() {
      if (isPhraseMode) {
        _phraseCollected = target;
      } else {
        _wordCollected = target;
      }
    });
    final confirmed = widget.onToggleCollectTarget != null
        ? await widget.onToggleCollectTarget!(
            target,
            _activeWord,
            _activeLookup,
          )
        : await widget.onToggleCollect(target);
    if (mounted) {
      setState(() {
        if (isPhraseMode) {
          _phraseCollected = confirmed;
        } else {
          _wordCollected = confirmed;
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final activeLookup = _activeLookup;
    final entry = activeLookup.entry;
    final activeWord = _activeWord;
    final showLemma =
        !_showPhrase &&
        activeLookup.isFromBundledDict &&
        activeLookup.matchedLemma !=
            DictionaryService.normalizeWord(activeWord);
    final canSpeak = widget.onSpeakTarget != null || widget.onSpeakWord != null;
    final canAiExplain =
        widget.onRequestAiExplainTarget != null ||
        widget.onRequestAiExplain != null;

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

              // Multi-word phrase / idiom detection switcher
              if (widget.phraseMatch != null) ...[
                Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: p.surfaceElevated,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: p.border),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: GestureDetector(
                          key: const Key('lookup_mode_word'),
                          onTap: () => _switchMode(false),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 160),
                            padding: const EdgeInsets.symmetric(
                              vertical: 7,
                              horizontal: 10,
                            ),
                            decoration: BoxDecoration(
                              color: !_showPhrase
                                  ? p.surface
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(9),
                            ),
                            child: Text(
                              '单词 · ${widget.rawWord}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: !_showPhrase ? p.inkPrimary : p.inkMuted,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: GestureDetector(
                          key: const Key('lookup_mode_phrase'),
                          onTap: () => _switchMode(true),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 160),
                            padding: const EdgeInsets.symmetric(
                              vertical: 7,
                              horizontal: 10,
                            ),
                            decoration: BoxDecoration(
                              color: _showPhrase
                                  ? p.accent
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(9),
                            ),
                            child: Text(
                              '短语 · ${widget.phraseMatch!.entry.word}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: _showPhrase ? Colors.white : p.accent,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],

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
                              activeWord,
                              key: const Key('lookup_word_title'),
                              style: TextStyle(
                                fontSize: _showPhrase ? 22 : 26,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.5,
                                color: p.inkPrimary,
                              ),
                            ),
                            if (canSpeak)
                              InkWell(
                                key: const Key('lookup_speak_word_btn'),
                                onTap: () {
                                  HapticFeedback.selectionClick();
                                  if (widget.onSpeakTarget != null) {
                                    widget.onSpeakTarget!(activeWord);
                                  } else {
                                    widget.onSpeakWord?.call();
                                  }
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
                                  '原形: ${activeLookup.matchedLemma}',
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
                            if (entry.phonetic.isNotEmpty) ...[
                              Text(
                                entry.phonetic,
                                style: TextStyle(
                                  fontSize: 14,
                                  color: p.inkMuted,
                                  fontFamily: 'Courier',
                                ),
                              ),
                              const SizedBox(width: 8),
                            ],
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
                      _showPhrase
                          ? '短语识别'
                          : activeLookup.isFromBundledDict
                          ? '离线词典'
                          : '语境兜底',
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
              if (canAiExplain) ...[
                _buildAiExplainSection(p),
                const SizedBox(height: 14),
              ] else
                const SizedBox(height: 6),

              // Micro-interaction #4: Elastic Bounce Collect Button
              SizedBox(
                width: double.infinity,
                child: BounceBookmarkButton(
                  key: const Key('lookup_collect_button'),
                  isCollected: _activeCollected,
                  activeColor: p.accent,
                  inactiveColor: p.accent,
                  label: _activeCollected
                      ? (_showPhrase ? '已收藏短语到生词本（点击取消）' : '已收藏到生词本（点击取消）')
                      : (_showPhrase ? '收藏短语到生词本' : '收藏到生词本'),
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
