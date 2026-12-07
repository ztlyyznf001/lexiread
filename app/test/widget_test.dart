import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lexiread/app/providers.dart';
import 'package:lexiread/core/analytics/analytics_service.dart';
import 'package:lexiread/core/analytics/performance_monitor.dart';
import 'package:lexiread/core/db/app_database.dart';
import 'package:lexiread/core/network/network_state.dart';
import 'package:lexiread/core/widgets/interactive_hero_route.dart';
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

  testWidgets(
    'RouteParallaxUnderlay & InteractiveHeroPageRoute never remount child state on pop or swipe cancel',
    (WidgetTester tester) async {
      int homeInitCount = 0;
      int homeDisposeCount = 0;
      int detailInitCount = 0;
      int detailDisposeCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: RouteParallaxUnderlay(
            child: _MountProbe(
              onInit: () => homeInitCount++,
              onDispose: () => homeDisposeCount++,
              child: Builder(
                builder: (ctx) => Scaffold(
                  body: Center(
                    child: ElevatedButton(
                      key: const Key('push_detail_btn'),
                      onPressed: () {
                        Navigator.of(ctx).push(
                          InteractiveHeroPageRoute<void>(
                            builder: (_) => _MountProbe(
                              onInit: () => detailInitCount++,
                              onDispose: () => detailDisposeCount++,
                              child: Scaffold(
                                body: Center(
                                  child: ElevatedButton(
                                    key: const Key('pop_detail_btn'),
                                    onPressed: () => Navigator.of(ctx).pop(),
                                    child: const Text('Back'),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                      child: const Text('Open'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      expect(homeInitCount, 1);
      expect(homeDisposeCount, 0);

      // Push InteractiveHeroPageRoute (underlayDepth 0 -> 1)
      await tester.tap(find.byKey(const Key('push_detail_btn')));
      await tester.pumpAndSettle();
      expect(homeInitCount, 1);
      expect(homeDisposeCount, 0);
      expect(detailInitCount, 1);
      expect(detailDisposeCount, 0);

      // Start a right-swipe and release below commit threshold (spring cancel back to 0)
      await tester.drag(
        find.byKey(const Key('pop_detail_btn')),
        const Offset(60, 0),
      );
      await tester.pumpAndSettle();
      expect(detailInitCount, 1);
      expect(detailDisposeCount, 0);

      // Pop back to home (underlayDepth 1 -> 0): underlying home must NEVER remount
      await tester.tap(find.byKey(const Key('pop_detail_btn')));
      await tester.pumpAndSettle();
      expect(homeInitCount, 1);
      expect(homeDisposeCount, 0);
      expect(detailDisposeCount, 1);
    },
  );

  testWidgets(
    'Offstage IndexedStack tab wrapped in HeroMode(enabled: false) never launches ghost Hero on slide push/pop',
    (WidgetTester tester) async {
      int shuttleCalls = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: IndexedStack(
            index: 1,
            children: [
              HeroMode(
                enabled: false,
                child: Hero(
                  tag: 'article-cover-ghost-test',
                  flightShuttleBuilder: (ctx, anim, dir, fromCtx, toCtx) {
                    shuttleCalls++;
                    return const SizedBox.shrink();
                  },
                  child: const SizedBox(width: 200, height: 120),
                ),
              ),
              Builder(
                builder: (ctx) => Scaffold(
                  body: Center(
                    child: ElevatedButton(
                      key: const Key('vocab_jump_btn'),
                      onPressed: () {
                        Navigator.of(ctx).push(
                          InteractiveHeroPageRoute<void>(
                            useSlideTransition: true,
                            builder: (_) => HeroMode(
                              enabled: false,
                              child: Scaffold(
                                body: Column(
                                  children: [
                                    Hero(
                                      tag: 'article-cover-ghost-test',
                                      flightShuttleBuilder:
                                          (ctx, anim, dir, fromCtx, toCtx) {
                                            shuttleCalls++;
                                            return const SizedBox.shrink();
                                          },
                                      child: const SizedBox(
                                        width: 300,
                                        height: 200,
                                      ),
                                    ),
                                    ElevatedButton(
                                      key: const Key('vocab_back_btn'),
                                      onPressed: () => Navigator.of(ctx).pop(),
                                      child: const Text('Back'),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                      child: const Text('Jump'),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('vocab_jump_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      await tester.pumpAndSettle();
      expect(shuttleCalls, 0);

      await tester.tap(find.byKey(const Key('vocab_back_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      await tester.pumpAndSettle();
      expect(shuttleCalls, 0);
    },
  );
}

class _MountProbe extends StatefulWidget {
  const _MountProbe({
    required this.onInit,
    required this.onDispose,
    required this.child,
  });

  final VoidCallback onInit;
  final VoidCallback onDispose;
  final Widget child;

  @override
  State<_MountProbe> createState() => _MountProbeState();
}

class _MountProbeState extends State<_MountProbe> {
  @override
  void initState() {
    super.initState();
    widget.onInit();
  }

  @override
  void dispose() {
    widget.onDispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
