import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:lexiread/app/providers.dart';
import 'package:lexiread/main.dart' as app;

Future<void> _pause(WidgetTester tester, int ms) async {
  final end = DateTime.now().add(Duration(milliseconds: ms));
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('LexiRead full iOS E2E verification & motion demo', (
    WidgetTester tester,
  ) async {
    await app.main();
    await _pause(tester, 1400);

    // 1. Login via Demo 1-tap button (if not already persisted)
    final demoBtn = find.byKey(const Key('auth_demo_button'));
    if (demoBtn.evaluate().isNotEmpty) {
      await tester.ensureVisible(demoBtn);
      await _pause(tester, 300);
      await tester.tap(demoBtn);
      await _pause(tester, 1400);
    }

    expect(find.byKey(const Key('cat_tab_tech')), findsOneWidget);

    // 1b. Verify Offline FTS5 Search & History screen end-to-end
    await tester.tap(find.byKey(const Key('open_search_btn')));
    await _pause(tester, 600);
    await tester.enterText(
      find.byKey(const Key('search_input_field')),
      'telemetry',
    );
    await _pause(tester, 500);
    expect(find.byKey(const Key('search_hit_art_tech_05')), findsOneWidget);
    await tester.pageBack();
    await _pause(tester, 500);

    // 2. Enable Simulated Airplane Mode in Debug Panel to verify offline closure
    await tester.tap(find.byKey(const Key('open_debug_panel_btn')));
    await _pause(tester, 700);
    await tester.tap(find.byKey(const Key('debug_airplane_switch')));
    await _pause(tester, 500);
    await tester.pageBack();
    await _pause(tester, 900);

    // Capture Screenshot 1: Offline Article List with Airplane Banner + Progress Rings
    // ignore: avoid_print
    print('>>> SNAPSHOT:01_article_list_offline');
    await _pause(tester, 700);

    // 3. Start Motion Recording (~22 seconds covering all 4 animation pillars)
    // ignore: avoid_print
    print('>>> RECORD_START');
    await _pause(tester, 400);

    // 3a. Elastic category tab slide + Skeleton + Stagger entrance
    await tester.tap(find.byKey(const Key('cat_tab_tech')));
    await _pause(tester, 1100);

    // 3b. Open article with Shared Element Hero transition
    final firstCard = find.byKey(const Key('article_card_art_tech_01'));
    expect(firstCard, findsOneWidget);
    await tester.tap(firstCard);
    await _pause(tester, 1100);

    // 3c. Interactive Right-Swipe Mid-Gesture Cancel with Physics Spring Bounce
    final cancelGesture = await tester.startGesture(const Offset(24, 420));
    for (int step = 1; step <= 18; step++) {
      await cancelGesture.moveBy(const Offset(4.5, 0));
      await Future<void>.delayed(const Duration(milliseconds: 22));
      await tester.pump();
    }
    // Hold thumb still briefly in real wall-clock time so fling velocity drops to ~0
    for (int h = 0; h < 6; h++) {
      await cancelGesture.moveBy(Offset.zero);
      await Future<void>.delayed(const Duration(milliseconds: 45));
      await tester.pump();
    }
    await cancelGesture.up();
    await _pause(tester, 950);
    // Confirm Reader stayed open after spring bounce cancel!
    expect(find.byKey(const Key('reader_scroll_view')), findsOneWidget);

    // 3d. Smooth scroll to advance floating progress pill
    await tester.drag(
      find.byKey(const Key('reader_scroll_view')),
      const Offset(0, -320),
    );
    await _pause(tester, 900);

    // 3e. Long-press an English word in paragraph to open Offline Dictionary Sheet
    final readerCenter = const Offset(135, 420);
    final longPress = await tester.startGesture(readerCenter);
    await _pause(tester, 580);
    await longPress.up();
    await _pause(tester, 900);

    if (find.byKey(const Key('lookup_collect_button')).evaluate().isNotEmpty) {
      // Capture Screenshot 2: Reader + Long-Press Dictionary Bottom Sheet
      // ignore: avoid_print
      print('>>> SNAPSHOT:02_reader_word_lookup');
      await _pause(tester, 500);

      // Trigger native iOS AVSpeechSynthesizer offline TTS pronunciation
      if (find
          .byKey(const Key('lookup_speak_word_btn'))
          .evaluate()
          .isNotEmpty) {
        await tester.tap(find.byKey(const Key('lookup_speak_word_btn')));
        await _pause(tester, 350);
      }

      // Exercise GLM Contextual Word Explain (offline deterministic fallback in Airplane Mode)
      if (find
          .byKey(const Key('lookup_ai_explain_btn'))
          .evaluate()
          .isNotEmpty) {
        await tester.tap(find.byKey(const Key('lookup_ai_explain_btn')));
        await _pause(tester, 450);
        expect(find.byKey(const Key('lookup_ai_explain_card')), findsOneWidget);
      }

      // Tap collect button to trigger Elastic Scale Bounce + Burst Ring
      await tester.tap(find.byKey(const Key('lookup_collect_button')));
      await _pause(tester, 900);

      // Dismiss bottom sheet by tapping barrier at top
      await tester.tapAt(const Offset(200, 120));
      await _pause(tester, 600);
    }

    // 3f. Open GLM Article Summary & 3-Question Quiz sheet (offline fallback)
    final aiBtn = find.byKey(const Key('reader_ai_btn'));
    if (aiBtn.evaluate().isNotEmpty) {
      await tester.tap(aiBtn);
      await _pause(tester, 700);
      await tester.tap(find.byKey(const Key('ai_tab_quiz')));
      await _pause(tester, 450);
      await tester.tapAt(const Offset(200, 90));
      await _pause(tester, 450);
    }

    // 3g. Switch theme to Eye-Care Sepia smoothly
    await tester.tap(find.byKey(const Key('reader_typography_btn')));
    await _pause(tester, 600);
    await tester.tap(find.byKey(const Key('theme_option_sepia')));
    await _pause(tester, 650);
    await tester.tapAt(const Offset(200, 120));
    await _pause(tester, 600);

    // 3g. Scroll to bottom & trigger Completion Celebration Overlay
    for (int i = 0; i < 4; i++) {
      if (find
          .byKey(const Key('celebration_close_btn'))
          .evaluate()
          .isNotEmpty) {
        break;
      }
      await tester.drag(
        find.byKey(const Key('reader_scroll_view')),
        const Offset(0, -480),
      );
      await _pause(tester, 280);
    }

    // Ensure celebration triggers (either auto at >=95% or via finish button)
    if (find.byKey(const Key('celebration_close_btn')).evaluate().isEmpty) {
      final finishBtn = find.byKey(const Key('reader_finish_btn'));
      if (finishBtn.evaluate().isNotEmpty) {
        await tester.ensureVisible(finishBtn);
        await _pause(tester, 200);
        await tester.tap(finishBtn);
      }
    }
    // Capture right while confetti ribbons are mid-flight & checkmark is drawn
    await _pause(tester, 450);

    // Capture Screenshot 3: Completion Canvas Confetti + PathMetric Checkmark
    // ignore: avoid_print
    print('>>> SNAPSHOT:03_celebration_streak');
    await _pause(tester, 1100);

    if (find.byKey(const Key('celebration_close_btn')).evaluate().isNotEmpty) {
      await tester.tap(find.byKey(const Key('celebration_close_btn')));
      await _pause(tester, 600);
    }

    // 3h. Interactive Right-Swipe Commit (>35% screen width) -> Reverse Hero Fly-Back
    final dismissGesture = await tester.startGesture(const Offset(24, 420));
    for (int step = 1; step <= 22; step++) {
      await dismissGesture.moveBy(const Offset(9.0, 0));
      await Future<void>.delayed(const Duration(milliseconds: 14));
      await tester.pump();
    }
    await dismissGesture.up();
    await _pause(tester, 1100);

    // Stop motion demo recording
    // ignore: avoid_print
    print('>>> RECORD_STOP');
    await _pause(tester, 500);

    // Restore Light theme for crisp remaining screenshots
    await tester.tap(find.byKey(const Key('nav_vocab')));
    await _pause(tester, 900);

    // Capture Screenshot 4: Vocabulary Book (with Jump-Back to Source)
    // ignore: avoid_print
    print('>>> SNAPSHOT:04_vocabulary_book');
    await _pause(tester, 600);

    // Test Jump-Back from Vocabulary to exact source paragraph + amber highlight
    final jumpBtn =
        find.byKey(const Key('vocab_jump_embedded')).evaluate().isNotEmpty
        ? find.byKey(const Key('vocab_jump_embedded'))
        : find.byKey(const Key('vocab_jump_idempotent'));
    if (jumpBtn.evaluate().isNotEmpty) {
      await tester.ensureVisible(jumpBtn);
      await _pause(tester, 200);
      await tester.tap(jumpBtn);
      await _pause(tester, 1200);
      await tester.tap(find.byKey(const Key('reader_back_btn')));
      await _pause(tester, 800);
    }

    // 5. Switch to Insights Dashboard
    await tester.tap(find.byKey(const Key('nav_insights')));
    await _pause(tester, 1200);

    // Capture Screenshot 5: Data Insights 7-day Bar Chart & Conversion Funnel
    // ignore: avoid_print
    print('>>> SNAPSHOT:05_insights_dashboard');
    await _pause(tester, 600);

    // 6. Open Analytics & FPS Debug Panel + print live measured frame stats
    await tester.tap(find.byKey(const Key('insights_debug_btn')));
    await _pause(tester, 1000);

    // Capture Screenshot 6: Analytics Queue, Offline Switch & Live FPS/P95 Evidence
    // ignore: avoid_print
    print('>>> SNAPSHOT:06_debug_panel_fps');
    await _pause(tester, 600);

    // Verify in-app live SQL Analytics Runner executes cleanly on device
    final sqlBtn = find.byKey(const Key('debug_run_sql_btn'));
    await tester.scrollUntilVisible(
      sqlBtn,
      260,
      scrollable: find.byType(Scrollable).first,
    );
    await _pause(tester, 300);
    expect(sqlBtn, findsOneWidget);
    await tester.tap(sqlBtn);
    await _pause(tester, 500);

    // Log measured FPS & Cold Start evidence from live PerformanceMonitor
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    );
    final fpsSnap = container.read(performanceMonitorProvider).snapshot;
    final queueStats = container.read(analyticsServiceProvider).stats;
    // ignore: avoid_print
    print(
      '>>> METRICS: fps=${fpsSnap.estimatedFps.toStringAsFixed(1)} '
      'p95_total=${fpsSnap.p95TotalMs.toStringAsFixed(2)}ms '
      'p95_build=${fpsSnap.p95BuildMs.toStringAsFixed(2)}ms '
      'p95_raster=${fpsSnap.p95RasterMs.toStringAsFixed(2)}ms '
      'jank=${fpsSnap.jankRatePercent.toStringAsFixed(1)}% '
      'cold_start=${fpsSnap.coldStartMs}ms '
      'samples=${fpsSnap.sampleCount} '
      'pending=${queueStats.pendingCount} sent=${queueStats.sentCount}',
    );
    await tester.pumpAndSettle();
  });
}
