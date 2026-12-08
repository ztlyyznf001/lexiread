import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lexiread/app/providers.dart';
import 'package:lexiread/app/theme.dart';
import 'package:lexiread/core/analytics/analytics_service.dart';
import 'package:lexiread/core/db/models.dart';
import 'package:lexiread/features/vocabulary/dictionary_service.dart';
import 'package:lexiread/features/vocabulary/sm2_scheduler.dart';
import 'package:lexiread/features/vocabulary/vocab_flashcard_screen.dart';
import 'package:lexiread/features/vocabulary/vocabulary_provider.dart';
import 'package:lexiread/features/vocabulary/vocabulary_repository.dart';
import 'package:lexiread/features/vocabulary/word_lookup_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubVocabRepo implements VocabularyRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubAnalytics implements AnalyticsService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeVocabNotifier extends VocabularyNotifier {
  _FakeVocabNotifier(List<VocabularyEntry> initial)
    : super(
        repo: _StubVocabRepo(),
        analytics: _StubAnalytics(),
        readUserId: () => 'u_fake',
      ) {
    state = VocabularyState(items: initial);
  }

  final List<Sm2Rating> recordedRatings = [];

  @override
  Future<void> load() async {}

  @override
  Future<VocabularyEntry?> recordReview({
    required VocabularyEntry entry,
    required Sm2Rating rating,
    int responseMs = 0,
  }) async {
    recordedRatings.add(rating);
    final res = Sm2Scheduler.schedule(
      easeFactor: entry.easeFactor,
      intervalDays: entry.intervalDays,
      reviewCount: entry.reviewCount,
      rating: rating,
    );
    final updated = entry.copyWith(
      easeFactor: res.easeFactor,
      intervalDays: res.intervalDays,
      reviewCount: res.reviewCount,
      nextReviewAt: res.nextReviewAt,
      lastReviewedAt: DateTime.now().millisecondsSinceEpoch,
    );
    state = state.copyWith(
      items: state.items.map((e) => e.id == entry.id ? updated : e).toList(),
    );
    return updated;
  }
}

void main() {
  test('SM-2 scheduler follows standard interval & ease bounds', () {
    final now = DateTime.fromMillisecondsSinceEpoch(1700000000000);

    // First review: Good -> 1 day, count=1
    final r1 = Sm2Scheduler.schedule(
      easeFactor: 2.5,
      intervalDays: 0,
      reviewCount: 0,
      rating: Sm2Rating.good,
      now: now,
    );
    expect(r1.reviewCount, 1);
    expect(r1.intervalDays, 1);
    expect(r1.easeFactor, closeTo(2.5, 0.01));

    // Second review: Good -> 6 days, count=2
    final r2 = Sm2Scheduler.schedule(
      easeFactor: r1.easeFactor,
      intervalDays: r1.intervalDays,
      reviewCount: r1.reviewCount,
      rating: Sm2Rating.good,
      now: now,
    );
    expect(r2.reviewCount, 2);
    expect(r2.intervalDays, 6);

    // Third review: Easy -> > 6 days & ease increases
    final r3 = Sm2Scheduler.schedule(
      easeFactor: r2.easeFactor,
      intervalDays: r2.intervalDays,
      reviewCount: r2.reviewCount,
      rating: Sm2Rating.easy,
      now: now,
    );
    expect(r3.reviewCount, 3);
    expect(r3.intervalDays, greaterThan(15));
    expect(r3.easeFactor, greaterThan(2.5));

    // Lapse: Again -> resets reviewCount to 0 and schedules 10-minute short-term retest; ease floor >= 1.3
    var ef = 1.4;
    for (int i = 0; i < 6; i++) {
      final lapse = Sm2Scheduler.schedule(
        easeFactor: ef,
        intervalDays: 10,
        reviewCount: 3,
        rating: Sm2Rating.again,
        now: now,
      );
      expect(lapse.reviewCount, 0);
      expect(lapse.intervalDays, 0);
      expect(lapse.intervalLabel, '10 分钟');
      expect(lapse.easeFactor, greaterThanOrEqualTo(1.3));
      ef = lapse.easeFactor;
    }
  });

  test(
    'Expanded offline dictionary has 1500+ entries and detects idioms/phrases',
    () async {
      final jsonStr = await File('assets/seed/dictionary.json').readAsString();
      final service = DictionaryService();
      await service.ensureLoaded(jsonOverride: jsonStr);

      expect(service.entryCount, greaterThanOrEqualTo(1500));
      expect(service.phraseCount, greaterThanOrEqualTo(75));

      // Multi-word phrase detection
      final phrase1 = service.findPhraseMatch(
        rawWord: 'thumb',
        contextSentence:
            'As a rule of thumb, offline reads should stay under 16ms.',
      );
      expect(phrase1, isNotNull);
      expect(phrase1!.entry.word, 'rule of thumb');

      final phrase2 = service.findPhraseMatch(
        rawWord: 'out',
        contextSentence:
            'Engineers carry out schema migrations inside transactions.',
      );
      expect(phrase2, isNotNull);
      expect(phrase2!.entry.word, 'carry out');

      // Paragraph key term extraction for offline bilingual gloss
      final terms = service.extractParagraphKeyTerms(
        'As a rule of thumb, pragmatic architecture keeps offline latency predictable.',
        maxItems: 5,
      );
      expect(terms, isNotEmpty);
      expect(terms.any((t) => t.word == 'rule of thumb'), isTrue);
    },
  );

  test(
    'ReaderThemeMode.system resolves dynamically to light or dark palette',
    () {
      expect(
        LexiPalette.ofMode(
          ReaderThemeMode.system,
          platformBrightness: Brightness.light,
        ).brightness,
        Brightness.light,
      );
      expect(
        LexiPalette.ofMode(
          ReaderThemeMode.system,
          platformBrightness: Brightness.dark,
        ).brightness,
        Brightness.dark,
      );
    },
  );

  testWidgets(
    'VocabFlashcardScreen flips card, rates SM-2, and shows completion summary',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      final sampleEntry = VocabularyEntry(
        id: 'v_1',
        userId: 'u_fake',
        word: 'pragmatic',
        wordNormalized: 'pragmatic',
        phonetic: '/præɡˈmæt.ɪk/',
        partOfSpeech: 'adj.',
        meaningZh: '务实的；讲求实效的',
        meaningEn: 'dealing with things sensibly and realistically',
        exampleSentence: 'A pragmatic design avoids over-engineering.',
        articleId: 'art_tech_01',
        articleTitle: 'Why Offline-First Apps Feel Instant',
        paragraphIndex: 0,
        contextSentence:
            'A pragmatic architecture writes to local SQLite first.',
        createdAt: 1700000000000,
        updatedAt: 1700000000000,
      );

      final fakeNotifier = _FakeVocabNotifier([sampleEntry]);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            vocabularyProvider.overrideWith((ref) => fakeNotifier),
          ],
          child: const MaterialApp(home: VocabFlashcardScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('flashcard_front_word')), findsOneWidget);
      expect(find.text('pragmatic'), findsOneWidget);

      // Reveal answer
      await tester.tap(find.byKey(const Key('flashcard_reveal_btn')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('flashcard_back_meaning')), findsOneWidget);
      expect(find.byKey(const Key('flashcard_rate_good')), findsOneWidget);

      // Submit "认识" (Good) rating
      await tester.tap(find.byKey(const Key('flashcard_rate_good')));
      await tester.pumpAndSettle();

      expect(fakeNotifier.recordedRatings, [Sm2Rating.good]);
      expect(find.byKey(const Key('flashcard_done_view')), findsOneWidget);
    },
  );

  testWidgets(
    'WordLookupSheet toggles between single word and detected multi-word phrase',
    (tester) async {
      const wordLookup = DictionaryLookupResult(
        entry: DictionaryEntry(
          word: 'thumb',
          phonetic: '/θʌm/',
          partOfSpeech: 'n.',
          meaningZh: '拇指',
          meaningEn: 'the short thick first digit of the human hand',
          exampleSentence: 'He gave a thumbs up.',
        ),
        isFromBundledDict: true,
        matchedLemma: 'thumb',
      );
      const phraseLookup = DictionaryLookupResult(
        entry: DictionaryEntry(
          word: 'rule of thumb',
          phonetic: '/ˌruːl əv ˈθʌm/',
          partOfSpeech: 'phrase',
          meaningZh: '经验法则；实用估算标准',
          meaningEn: 'a broadly accurate guide or principle based on practice',
          exampleSentence: 'As a rule of thumb, keep frames under 16ms.',
        ),
        isFromBundledDict: true,
        matchedLemma: 'rule of thumb',
      );

      String? collectedTarget;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: WordLookupSheet(
              rawWord: 'thumb',
              lookupResult: wordLookup,
              phraseMatch: phraseLookup,
              contextSentence: 'As a rule of thumb, keep frames under 16ms.',
              initiallyCollected: false,
              palette: LexiPalette.light,
              onToggleCollect: (v) async => v,
              onToggleCollectTarget: (next, targetWord, targetLookup) async {
                collectedTarget = targetWord;
                return next;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('thumb'), findsOneWidget);
      expect(find.byKey(const Key('lookup_mode_phrase')), findsOneWidget);

      await tester.tap(find.byKey(const Key('lookup_mode_phrase')));
      await tester.pumpAndSettle();

      expect(find.text('rule of thumb'), findsOneWidget);
      expect(find.text('经验法则；实用估算标准'), findsOneWidget);

      await tester.tap(find.byKey(const Key('lookup_collect_button')));
      await tester.pumpAndSettle();
      expect(collectedTarget, 'rule of thumb');
    },
  );
}
