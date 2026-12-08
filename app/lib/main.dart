import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app/home_shell.dart';
import 'app/providers.dart';
import 'app/theme.dart';
import 'core/analytics/analytics_schema.dart';
import 'core/analytics/performance_monitor.dart';
import 'core/db/app_database.dart';
import 'features/auth/login_screen.dart';

Future<void> main() async {
  final launchStopwatch = Stopwatch()..start();
  WidgetsFlutterBinding.ensureInitialized();

  try {
    final appDb = AppDatabase();
    // Parallelize SharedPreferences + SQLite open to cut cold-start blocking time
    final boot = await Future.wait<dynamic>([
      SharedPreferences.getInstance(),
      appDb.database,
    ]);
    final prefs = boot[0] as SharedPreferences;
    await appDb.seedInitialData(prefs: prefs);

    final perfMonitor = PerformanceMonitor()..attach();

    runApp(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          appDatabaseProvider.overrideWithValue(appDb),
          performanceMonitorProvider.overrideWith((ref) => perfMonitor),
        ],
        child: LexiReadApp(launchStopwatch: launchStopwatch),
      ),
    );
  } catch (err, st) {
    debugPrint('LexiRead boot failed: $err\n$st');
    runApp(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          backgroundColor: const Color(0xFFFAF8F3),
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Center(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.error_outline_rounded,
                        size: 48,
                        color: Color(0xFFC85A32),
                      ),
                      const SizedBox(height: 12),
                      const Text(
                        'LexiRead 启动初始化失败',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '$err',
                        style: const TextStyle(
                          fontSize: 13,
                          color: Colors.black54,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class LexiReadApp extends ConsumerStatefulWidget {
  const LexiReadApp({super.key, this.launchStopwatch});

  final Stopwatch? launchStopwatch;

  @override
  ConsumerState<LexiReadApp> createState() => _LexiReadAppState();
}

class _LexiReadAppState extends ConsumerState<LexiReadApp> {
  bool _coldStartRecorded = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_coldStartRecorded) return;
      _coldStartRecorded = true;
      final elapsedMs = widget.launchStopwatch?.elapsedMilliseconds ?? 0;
      widget.launchStopwatch?.stop();

      ref.read(performanceMonitorProvider).recordColdStartMs(elapsedMs);
      final analytics = ref.read(analyticsServiceProvider);
      final restored = ref.read(authProvider).isAuthenticated;
      unawaited(
        analytics
            .track(AnalyticsEventName.appOpen, {
              'launch_type': 'cold',
              'cold_start_ms': elapsedMs,
              'restored_session': restored,
            })
            .then((_) => analytics.flushOnColdStart()),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final prefs = ref.watch(readerPreferencesProvider);
    final auth = ref.watch(authProvider);

    final isSystem = prefs.themeMode == ReaderThemeMode.system;
    final lightTheme = buildAppTheme(
      isSystem ? ReaderThemeMode.light : prefs.themeMode,
      platformBrightness: Brightness.light,
    );
    final darkTheme = buildAppTheme(
      isSystem ? ReaderThemeMode.dark : prefs.themeMode,
      platformBrightness: Brightness.dark,
    );
    final materialThemeMode = isSystem
        ? ThemeMode.system
        : (prefs.themeMode == ReaderThemeMode.dark
              ? ThemeMode.dark
              : ThemeMode.light);

    return MaterialApp(
      title: 'LexiRead',
      debugShowCheckedModeBanner: false,
      theme: lightTheme,
      darkTheme: darkTheme,
      themeMode: materialThemeMode,
      builder: (context, child) {
        final palette = LexiPalette.of(context, prefs.themeMode);
        final isDark = palette.brightness == Brightness.dark;
        final overlayStyle = SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
          statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
          systemNavigationBarColor: palette.surface,
          systemNavigationBarIconBrightness: isDark
              ? Brightness.light
              : Brightness.dark,
        );
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: overlayStyle,
          child: child ?? const SizedBox.shrink(),
        );
      },
      home: Builder(
        builder: (context) {
          final palette = LexiPalette.of(context, prefs.themeMode);
          if (auth.isInitializing) {
            return Scaffold(
              backgroundColor: palette.background,
              body: Center(
                child: CircularProgressIndicator(color: palette.accent),
              ),
            );
          }
          return auth.isAuthenticated ? const HomeShell() : const LoginScreen();
        },
      ),
    );
  }
}
