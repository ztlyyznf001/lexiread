import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

import '../../core/db/models.dart';

class DictionaryLookupResult {
  const DictionaryLookupResult({
    required this.entry,
    required this.matchedLemma,
    required this.isFromBundledDict,
  });

  final DictionaryEntry entry;
  final String matchedLemma;
  final bool isFromBundledDict;
}

/// Pure offline English dictionary + lightweight morphological lemmatizer.
/// Covers 300+ curated entries bundled in `assets/seed/dictionary.json` with
/// graceful inflection matching (`-s`, `-es`, `-ies`, `-ed`, `-ing`, `-ly`, `-er`, `-est`)
/// and contextual fallback so every word can be inspected & collected offline.
class DictionaryService {
  Map<String, DictionaryEntry> _entries = {};
  bool _loaded = false;

  bool get isLoaded => _loaded;
  int get entryCount => _entries.length;

  Future<void> ensureLoaded({String? jsonOverride}) async {
    if (_loaded) return;
    final raw =
        jsonOverride ??
        await rootBundle.loadString('assets/seed/dictionary.json');
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    _entries = decoded.map(
      (key, value) => MapEntry(
        key.toLowerCase(),
        DictionaryEntry.fromJson(value as Map<String, dynamic>),
      ),
    );
    _loaded = true;
  }

  /// Normalizes a raw English token by stripping punctuation and lowercasing.
  static String normalizeWord(String raw) {
    final cleaned = raw.replaceAll(RegExp(r"[^a-zA-Z'-]"), '').toLowerCase();
    return cleaned.replaceAll(RegExp(r"^['-]+|['-]+$"), '');
  }

  /// Generates candidate base forms (lemmas) ordered from most exact to broadest.
  static List<String> candidateLemmas(String normalized) {
    final candidates = <String>[normalized];
    if (normalized.length <= 3) return candidates;

    void add(String w) {
      if (w.length >= 2 && !candidates.contains(w)) candidates.add(w);
    }

    // Possessive / plural / 3rd-person singular
    if (normalized.endsWith("'s")) {
      add(normalized.substring(0, normalized.length - 2));
    }
    if (normalized.endsWith('ies') && normalized.length > 4) {
      add('${normalized.substring(0, normalized.length - 3)}y');
    }
    if (normalized.endsWith('es') && normalized.length > 4) {
      add(normalized.substring(0, normalized.length - 2));
      add(normalized.substring(0, normalized.length - 1));
    }
    if (normalized.endsWith('s') && !normalized.endsWith('ss')) {
      add(normalized.substring(0, normalized.length - 1));
    }

    // Past tense & participles
    if (normalized.endsWith('ied') && normalized.length > 4) {
      add('${normalized.substring(0, normalized.length - 3)}y');
    }
    if (normalized.endsWith('ed') && normalized.length > 4) {
      final stem = normalized.substring(0, normalized.length - 2);
      add(stem);
      add('${stem}e');
      if (stem.length >= 3 && stem[stem.length - 1] == stem[stem.length - 2]) {
        add(stem.substring(0, stem.length - 1));
      }
    }

    // Progressive / gerund
    if (normalized.endsWith('ing') && normalized.length > 5) {
      final stem = normalized.substring(0, normalized.length - 3);
      add(stem);
      add('${stem}e');
      if (stem.length >= 3 && stem[stem.length - 1] == stem[stem.length - 2]) {
        add(stem.substring(0, stem.length - 1));
      }
    }

    // Adverbs & comparatives
    if (normalized.endsWith('ily') && normalized.length > 5) {
      add('${normalized.substring(0, normalized.length - 3)}y');
    }
    if (normalized.endsWith('ly') && normalized.length > 4) {
      add(normalized.substring(0, normalized.length - 2));
    }
    if (normalized.endsWith('er') && normalized.length > 4) {
      final stem = normalized.substring(0, normalized.length - 2);
      add(stem);
      add('${stem}e');
    }
    if (normalized.endsWith('est') && normalized.length > 5) {
      final stem = normalized.substring(0, normalized.length - 3);
      add(stem);
      add('${stem}e');
    }

    return candidates;
  }

  DictionaryLookupResult lookup(String rawWord, {String contextSentence = ''}) {
    final normalized = normalizeWord(rawWord);
    final candidates = candidateLemmas(normalized);

    for (final c in candidates) {
      final hit = _entries[c];
      if (hit != null) {
        return DictionaryLookupResult(
          entry: hit,
          matchedLemma: c,
          isFromBundledDict: true,
        );
      }
    }

    // Contextual offline fallback so every word remains inspectable & collectible
    final posGuess = _guessPartOfSpeech(normalized);
    final fallback = DictionaryEntry(
      word: normalized.isEmpty ? rawWord : normalized,
      phonetic: '/$normalized/',
      partOfSpeech: posGuess.$1,
      meaningZh: '离线词表未收录核心释义（${posGuess.$2}，可结合原句收藏复习）',
      meaningEn:
          'Contextual English token encountered during offline reading; save to your vocabulary notebook to review in context.',
      exampleSentence: contextSentence.isNotEmpty
          ? contextSentence
          : 'Encountered "$rawWord" in article reading.',
      source: 'context_fallback',
    );
    return DictionaryLookupResult(
      entry: fallback,
      matchedLemma: normalized,
      isFromBundledDict: false,
    );
  }

  (String, String) _guessPartOfSpeech(String word) {
    if (word.endsWith('ly')) return ('adv.', '副词形态');
    if (word.endsWith('tion') ||
        word.endsWith('ment') ||
        word.endsWith('ness') ||
        word.endsWith('ity')) {
      return ('n.', '名词形态');
    }
    if (word.endsWith('ous') ||
        word.endsWith('ive') ||
        word.endsWith('able') ||
        word.endsWith('ful')) {
      return ('adj.', '形容词形态');
    }
    if (word.endsWith('ed') || word.endsWith('ing')) {
      return ('v.', '动词形态');
    }
    return ('word', '英文词元');
  }
}
