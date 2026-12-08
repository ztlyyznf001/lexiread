import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/widgets/interactive_hero_route.dart';
import '../reader/reader_screen.dart';
import 'article_repository.dart';

/// Offline SQLite FTS5 Full-Text Search screen with:
/// - Instant BM25-ranked title/summary/body search
/// - Keyword highlighting across titles & matched paragraph snippets
/// - Persisted per-user search history chips with remove/clear
/// - Direct jump into the matched paragraph inside [ReaderScreen]
class ArticleSearchScreen extends ConsumerStatefulWidget {
  const ArticleSearchScreen({super.key});

  @override
  ConsumerState<ArticleSearchScreen> createState() =>
      _ArticleSearchScreenState();
}

class _ArticleSearchScreenState extends ConsumerState<ArticleSearchScreen> {
  final _ctrl = TextEditingController();
  final _focusNode = FocusNode();
  Timer? _debounce;

  List<String> _history = const [];
  List<ArticleSearchHit> _hits = const [];
  bool _searching = false;
  int _lastQueryMs = 0;

  @override
  void initState() {
    super.initState();
    _loadHistory();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _ctrl.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _loadHistory() async {
    final userId = ref.read(authProvider).user?.id;
    if (userId == null) return;
    final list = await ref
        .read(articleRepositoryProvider)
        .fetchSearchHistory(userId);
    if (mounted) setState(() => _history = list);
  }

  void _onQueryChanged(String value) {
    _debounce?.cancel();
    if (value.trim().isEmpty) {
      setState(() {
        _hits = const [];
        _searching = false;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 140), () {
      _executeSearch(value, saveHistory: false);
    });
  }

  Future<void> _executeSearch(String query, {bool saveHistory = true}) async {
    final userId = ref.read(authProvider).user?.id;
    final trimmed = query.trim();
    if (userId == null || trimmed.isEmpty) return;

    setState(() => _searching = true);
    final repo = ref.read(articleRepositoryProvider);
    final sw = Stopwatch()..start();
    final hits = await repo.searchArticles(userId: userId, rawQuery: trimmed);
    sw.stop();

    if (saveHistory) {
      await repo.recordSearchQuery(userId, trimmed);
      await _loadHistory();
    }

    if (mounted) {
      setState(() {
        _hits = hits;
        _searching = false;
        _lastQueryMs = sw.elapsedMilliseconds;
      });
    }
  }

  Future<void> _openHit(ArticleSearchHit hit) async {
    HapticFeedback.lightImpact();
    final userId = ref.read(authProvider).user?.id;
    final q = _ctrl.text.trim();
    if (userId != null && q.isNotEmpty) {
      await ref.read(articleRepositoryProvider).recordSearchQuery(userId, q);
      await _loadHistory();
    }
    if (!mounted) return;
    final firstTerm = q.split(RegExp(r'\s+')).firstOrNull;
    await Navigator.of(context).push(
      InteractiveHeroPageRoute(
        useSlideTransition: true,
        builder: (_) => ReaderScreen(
          articleId: hit.item.article.id,
          initialArticle: hit.item.article,
          source: 'search',
          highlightParagraphIndex: hit.matchedParagraphIndex,
          highlightWord: firstTerm,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final prefs = ref.watch(readerPreferencesProvider);
    final palette = LexiPalette.of(context, prefs.themeMode);
    final query = _ctrl.text.trim();

    return Scaffold(
      backgroundColor: palette.background,
      appBar: AppBar(
        titleSpacing: 0,
        title: Padding(
          padding: const EdgeInsets.only(right: 14),
          child: TextField(
            key: const Key('search_input_field'),
            controller: _ctrl,
            focusNode: _focusNode,
            textInputAction: TextInputAction.search,
            onChanged: _onQueryChanged,
            onSubmitted: (v) => _executeSearch(v, saveHistory: true),
            style: TextStyle(fontSize: 15, color: palette.inkPrimary),
            decoration: InputDecoration(
              hintText: '全文搜索英文标题、正文或关键词（FTS5 离线）',
              hintStyle: TextStyle(fontSize: 13.5, color: palette.inkMuted),
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 10,
              ),
              prefixIcon: Icon(
                Icons.search_rounded,
                size: 20,
                color: palette.inkMuted,
              ),
              suffixIcon: query.isNotEmpty
                  ? IconButton(
                      icon: Icon(
                        Icons.close_rounded,
                        size: 18,
                        color: palette.inkMuted,
                      ),
                      onPressed: () {
                        _ctrl.clear();
                        _onQueryChanged('');
                      },
                    )
                  : null,
            ),
          ),
        ),
      ),
      body: query.isEmpty
          ? _buildHistoryView(palette)
          : _buildResultsView(palette, query),
    );
  }

  Widget _buildHistoryView(LexiPalette palette) {
    const suggestions = [
      'SQLite',
      'spring',
      'telemetry',
      'bookstores',
      'circadian',
      'coffee',
    ];
    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 30),
      children: [
        if (_history.isNotEmpty) ...[
          Row(
            children: [
              Text(
                '最近搜索',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                  color: palette.inkPrimary,
                ),
              ),
              const Spacer(),
              TextButton(
                onPressed: () async {
                  final uid = ref.read(authProvider).user?.id;
                  if (uid == null) return;
                  await ref
                      .read(articleRepositoryProvider)
                      .clearSearchHistory(uid);
                  await _loadHistory();
                },
                child: Text(
                  '清空历史',
                  style: TextStyle(fontSize: 12.5, color: palette.inkMuted),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _history.map((term) {
              return InputChip(
                label: Text(term),
                labelStyle: TextStyle(fontSize: 13, color: palette.inkPrimary),
                backgroundColor: palette.surface,
                side: BorderSide(color: palette.border),
                onPressed: () {
                  _ctrl.text = term;
                  _ctrl.selection = TextSelection.collapsed(
                    offset: term.length,
                  );
                  _executeSearch(term, saveHistory: true);
                },
                onDeleted: () async {
                  final uid = ref.read(authProvider).user?.id;
                  if (uid == null) return;
                  await ref
                      .read(articleRepositoryProvider)
                      .deleteSearchQuery(uid, term);
                  await _loadHistory();
                },
              );
            }).toList(),
          ),
          const SizedBox(height: 22),
        ],
        Text(
          '热门检索词（FTS5 离线秒查）',
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w800,
            color: palette.inkPrimary,
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: suggestions.map((s) {
            return ActionChip(
              key: Key('search_suggest_$s'),
              label: Text(s),
              labelStyle: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: palette.accent,
              ),
              backgroundColor: palette.accentSoft,
              side: BorderSide(color: palette.accent.withValues(alpha: 0.25)),
              onPressed: () {
                _ctrl.text = s;
                _ctrl.selection = TextSelection.collapsed(offset: s.length);
                _executeSearch(s, saveHistory: true);
              },
            );
          }).toList(),
        ),
      ],
    );
  }

  Widget _buildResultsView(LexiPalette palette, String query) {
    if (_searching) {
      return Center(child: CircularProgressIndicator(color: palette.accent));
    }
    if (_hits.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.search_off_rounded, size: 46, color: palette.inkMuted),
              const SizedBox(height: 10),
              Text(
                '未找到包含 “$query” 的文章',
                style: TextStyle(
                  fontSize: 15.5,
                  fontWeight: FontWeight.w700,
                  color: palette.inkPrimary,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '尝试更简短的英文词干，如 local、spring、telemetry',
                style: TextStyle(fontSize: 13, color: palette.inkMuted),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 8, 18, 6),
          child: Text(
            'FTS5 命中 ${_hits.length} 篇文章 · 耗时 $_lastQueryMs ms（离线索引）',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: palette.inkMuted,
            ),
          ),
        ),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 30),
            itemCount: _hits.length,
            separatorBuilder: (_, _) => const SizedBox(height: 12),
            itemBuilder: (context, index) {
              final hit = _hits[index];
              final art = hit.item.article;
              final cat = CategoryMeta.byKey(art.category);
              final diff = DifficultyMeta.byCode(art.difficulty);
              return GestureDetector(
                key: Key('search_hit_${art.id}'),
                onTap: () => _openHit(hit),
                child: Container(
                  padding: const EdgeInsets.all(15),
                  decoration: BoxDecoration(
                    color: palette.surface,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: palette.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          _miniBadge(cat.label, cat.color),
                          const SizedBox(width: 6),
                          _miniBadge(diff.code, diff.color),
                          const Spacer(),
                          if (hit.matchedParagraphIndex != null)
                            Text(
                              '命中第 ${hit.matchedParagraphIndex! + 1} 段',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: palette.accent,
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      _highlightedText(
                        text: art.title,
                        query: query,
                        baseStyle: TextStyle(
                          fontSize: 16.5,
                          fontWeight: FontWeight.w800,
                          height: 1.3,
                          color: palette.inkPrimary,
                        ),
                        palette: palette,
                        maxLines: 2,
                      ),
                      const SizedBox(height: 6),
                      _highlightedText(
                        text: hit.matchedSnippet,
                        query: query,
                        baseStyle: TextStyle(
                          fontSize: 13.5,
                          height: 1.48,
                          color: palette.inkSecondary,
                        ),
                        palette: palette,
                        maxLines: 3,
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _highlightedText({
    required String text,
    required String query,
    required TextStyle baseStyle,
    required LexiPalette palette,
    required int maxLines,
  }) {
    final terms = query
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .map(RegExp.escape)
        .toList();
    if (terms.isEmpty) {
      return Text(
        text,
        style: baseStyle,
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
      );
    }

    final regex = RegExp(terms.join('|'), caseSensitive: false);
    final spans = <InlineSpan>[];
    int lastEnd = 0;

    for (final m in regex.allMatches(text)) {
      if (m.start > lastEnd) {
        spans.add(TextSpan(text: text.substring(lastEnd, m.start)));
      }
      spans.add(
        TextSpan(
          text: text.substring(m.start, m.end),
          style: TextStyle(
            backgroundColor: palette.highlightBg,
            color: palette.inkPrimary,
            fontWeight: FontWeight.w800,
          ),
        ),
      );
      lastEnd = m.end;
    }
    if (lastEnd < text.length) {
      spans.add(TextSpan(text: text.substring(lastEnd)));
    }

    return Text.rich(
      TextSpan(style: baseStyle, children: spans),
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
    );
  }

  Widget _miniBadge(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }
}
