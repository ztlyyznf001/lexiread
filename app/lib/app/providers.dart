import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/ai/ai_service.dart';
import '../core/ai/glm_key_store.dart';
import '../core/analytics/analytics_service.dart';
import '../core/analytics/performance_monitor.dart';
import '../core/db/app_database.dart';
import '../core/network/network_state.dart';
import '../core/speech/offline_tts_service.dart';
import '../core/sync/sync_engine.dart';
import '../features/articles/article_list_provider.dart';
import '../features/articles/article_repository.dart';
import '../features/auth/auth_provider.dart';
import '../features/auth/auth_repository.dart';
import '../features/auth/token_storage.dart';
import '../features/insights/insights_repository.dart';
import '../features/vocabulary/dictionary_service.dart';
import '../features/vocabulary/vocabulary_provider.dart';
import '../features/vocabulary/vocabulary_repository.dart';
import 'theme.dart';

/// Root singletons initialized before `runApp` (overridden in `ProviderScope`).
final sharedPreferencesProvider = Provider<SharedPreferences>(
  (ref) => throw UnimplementedError('sharedPreferencesProvider not overridden'),
);

final appDatabaseProvider = Provider<AppDatabase>(
  (ref) => throw UnimplementedError('appDatabaseProvider not overridden'),
);

final performanceMonitorProvider = ChangeNotifierProvider<PerformanceMonitor>(
  (ref) =>
      throw UnimplementedError('performanceMonitorProvider not overridden'),
);

final dictionaryServiceProvider = Provider<DictionaryService>(
  (ref) => DictionaryService(),
);

final offlineTtsServiceProvider = Provider<OfflineTtsService>(
  (ref) => OfflineTtsService(),
);

final glmKeyStoreProvider = Provider<GlmKeyStore>(
  (ref) => GlmKeyStore(prefs: ref.watch(sharedPreferencesProvider)),
);

final aiServiceProvider = ChangeNotifierProvider<AiAssistantService>((ref) {
  final service = AiAssistantService(
    db: ref.watch(appDatabaseProvider),
    keyStore: ref.watch(glmKeyStoreProvider),
    readNetwork: () => ref.read(networkProvider),
    readJwt: () => ref.read(authProvider).user?.accessToken,
    analytics: ref.read(analyticsServiceProvider),
  );
  service.refreshConfig();
  return service;
});

/// Reader typography & theme preferences persisted in SharedPreferences.
class ReaderPreferencesNotifier extends StateNotifier<ReaderPreferences> {
  ReaderPreferencesNotifier(this._prefs)
    : super(
        ReaderPreferences(
          fontSize: _prefs.getDouble(_kFontSizeKey) ?? 18.0,
          lineHeight: _prefs.getDouble(_kLineHeightKey) ?? 1.72,
          themeMode: ReaderThemeMode.fromKey(_prefs.getString(_kThemeKey)),
        ),
      );

  static const _kFontSizeKey = 'lexi_reader_font_size';
  static const _kLineHeightKey = 'lexi_reader_line_height';
  static const _kThemeKey = 'lexi_reader_theme_mode';

  final SharedPreferences _prefs;

  Future<void> setFontSize(double size) async {
    state = state.copyWith(fontSize: size);
    await _prefs.setDouble(_kFontSizeKey, size);
  }

  Future<void> setLineHeight(double height) async {
    state = state.copyWith(lineHeight: height);
    await _prefs.setDouble(_kLineHeightKey, height);
  }

  Future<void> setThemeMode(ReaderThemeMode mode) async {
    state = state.copyWith(themeMode: mode);
    await _prefs.setString(_kThemeKey, mode.key);
  }
}

final readerPreferencesProvider =
    StateNotifierProvider<ReaderPreferencesNotifier, ReaderPreferences>((ref) {
      return ReaderPreferencesNotifier(ref.watch(sharedPreferencesProvider));
    });

final networkProvider =
    StateNotifierProvider<NetworkController, NetworkConfigState>((ref) {
      return NetworkController(
        ref.watch(sharedPreferencesProvider),
        connectivity: Connectivity(),
      );
    });

final syncEngineProvider = ChangeNotifierProvider<SyncEngine>((ref) {
  return SyncEngine(
    db: ref.watch(appDatabaseProvider),
    prefs: ref.watch(sharedPreferencesProvider),
    readNetwork: () => ref.read(networkProvider),
  );
});

final analyticsServiceProvider = ChangeNotifierProvider<AnalyticsService>((
  ref,
) {
  final transport = AdaptiveAnalyticsTransport(
    readNetwork: () => ref.read(networkProvider),
  );
  final service = AnalyticsService(
    db: ref.watch(appDatabaseProvider),
    prefs: ref.watch(sharedPreferencesProvider),
    readNetwork: () => ref.read(networkProvider),
    transport: transport,
  );
  // Auto-flush queued events when connectivity returns
  ref.read(networkProvider.notifier).addOnReconnectListener(() {
    service.flushBatch(forceIgnoreBackoff: true);
  });
  return service;
});

final authRepositoryProvider = Provider<AuthRepository>((ref) {
  final prefs = ref.watch(sharedPreferencesProvider);
  return AuthRepository(
    db: ref.watch(appDatabaseProvider),
    prefs: prefs,
    tokenStorage: SecureTokenStorage(fallbackPrefs: prefs),
    readNetwork: () => ref.read(networkProvider),
  );
});

final authProvider = StateNotifierProvider<AuthNotifier, AuthState>((ref) {
  final analytics = ref.read(analyticsServiceProvider);
  return AuthNotifier(
    ref.watch(authRepositoryProvider),
    onAuthChanged: (user) {
      analytics.setUserId(user?.id);
    },
  );
});

final articleRepositoryProvider = Provider<ArticleRepository>((ref) {
  return ArticleRepository(
    db: ref.watch(appDatabaseProvider),
    syncEngine: ref.read(syncEngineProvider),
  );
});

final vocabularyRepositoryProvider = Provider<VocabularyRepository>((ref) {
  return VocabularyRepository(
    db: ref.watch(appDatabaseProvider),
    syncEngine: ref.read(syncEngineProvider),
  );
});

final insightsRepositoryProvider = Provider<InsightsRepository>((ref) {
  return InsightsRepository(db: ref.watch(appDatabaseProvider));
});

final articleListProvider =
    StateNotifierProvider<ArticleListNotifier, ArticleListState>((ref) {
      return ArticleListNotifier(
        repo: ref.watch(articleRepositoryProvider),
        analytics: ref.read(analyticsServiceProvider),
        syncEngine: ref.read(syncEngineProvider),
        readNetwork: () => ref.read(networkProvider),
        readUserId: () => ref.read(authProvider).user?.id,
        readToken: () => ref.read(authProvider).user?.accessToken,
      );
    });

final vocabularyProvider =
    StateNotifierProvider<VocabularyNotifier, VocabularyState>((ref) {
      return VocabularyNotifier(
        repo: ref.watch(vocabularyRepositoryProvider),
        analytics: ref.read(analyticsServiceProvider),
        readUserId: () => ref.read(authProvider).user?.id,
      );
    });
