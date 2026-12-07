import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lexiread/app/providers.dart';
import 'package:lexiread/core/analytics/analytics_service.dart';
import 'package:lexiread/core/analytics/performance_monitor.dart';
import 'package:lexiread/core/db/app_database.dart';
import 'package:lexiread/core/network/network_state.dart';
import 'package:lexiread/main.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();

  testWidgets(
    'Offline Demo login enters HomeShell, filters categories, and opens Vocabulary',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(393 * 3, 852 * 3);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      late Directory tempDir;
      late SharedPreferences prefs;
      late AppDatabase appDb;

      await tester.runAsync(() async {
        tempDir = await Directory.systemTemp.createTemp(
          'lexiread_widget_test_',
        );
        SharedPreferences.setMockInitialValues({});
        prefs = await SharedPreferences.getInstance();
        appDb = AppDatabase(
          customDbPath: p.join(tempDir.path, 'widget.db'),
          customFactory: databaseFactoryFfi,
        );
        final seedJson = await File('assets/seed/articles.json').readAsString();
        await appDb.seedInitialData(articlesJsonOverride: seedJson);
      });

      final perf = PerformanceMonitor();
      addTearDown(() async {
        await tester.runAsync(() async {
          await appDb.close();
          if (tempDir.existsSync()) await tempDir.delete(recursive: true);
        });
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            appDatabaseProvider.overrideWithValue(appDb),
            performanceMonitorProvider.overrideWith((ref) => perf),
            networkProvider.overrideWith(
              (ref) => NetworkController(prefs, connectivity: null),
            ),
            analyticsServiceProvider.overrideWith((ref) {
              return AnalyticsService(
                db: appDb,
                prefs: prefs,
                readNetwork: () => ref.read(networkProvider),
                transport: AdaptiveAnalyticsTransport(
                  readNetwork: () => ref.read(networkProvider),
                ),
                startPeriodicTimer: false,
              );
            }),
          ],
          child: const LexiReadApp(),
        ),
      );

      // Wait for async auth session check
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 150)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));

      // Expect LoginScreen initially with Demo 1-tap button
      expect(find.byKey(const Key('auth_demo_button')), findsOneWidget);

      await tester.tap(find.byKey(const Key('auth_demo_button')));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 450)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 400)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      // Entered HomeShell -> ArticleListScreen + Bottom Navigation
      expect(find.byKey(const Key('cat_tab_tech')), findsOneWidget);
      expect(find.byKey(const Key('nav_vocab')), findsOneWidget);

      // Filter by Tech category
      await tester.tap(find.byKey(const Key('cat_tab_tech')));
      // Advance FakeAsync past 220ms shimmer delay, then allow SQLite FFI isolate to resolve
      await tester.pump(const Duration(milliseconds: 300));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.textContaining('Local-First'), findsWidgets);

      // Navigate to Vocabulary tab and verify seeded words are present
      await tester.tap(find.byKey(const Key('nav_vocab')));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('vocab_card_pragmatic')), findsOneWidget);

      // Unmount widget cleanly so periodic exposure timer cancels before teardown check
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
    },
  );
}
