import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

class StoredAuthSession {
  const StoredAuthSession({required this.userId, required this.token});

  final String userId;
  final String token;
}

/// Abstract persistence layer for auth credentials (JWT + active userId).
abstract class TokenStorage {
  Future<StoredAuthSession?> readSession();
  Future<void> writeSession({required String userId, required String token});
  Future<void> clearSession();
  String get backendLabel;
}

/// Pure SharedPreferences implementation (useful for tests or non-native targets).
class PrefsTokenStorage implements TokenStorage {
  PrefsTokenStorage(this._prefs);

  static const kTokenKey = 'lexi_auth_token';
  static const kUserIdKey = 'lexi_auth_user_id';

  final SharedPreferences _prefs;

  @override
  String get backendLabel => 'SharedPreferences';

  @override
  Future<StoredAuthSession?> readSession() async {
    final token = _prefs.getString(kTokenKey);
    final userId = _prefs.getString(kUserIdKey);
    if (token == null || token.isEmpty || userId == null || userId.isEmpty) {
      return null;
    }
    return StoredAuthSession(userId: userId, token: token);
  }

  @override
  Future<void> writeSession({
    required String userId,
    required String token,
  }) async {
    await _prefs.setString(kUserIdKey, userId);
    await _prefs.setString(kTokenKey, token);
  }

  @override
  Future<void> clearSession() async {
    await _prefs.remove(kUserIdKey);
    await _prefs.remove(kTokenKey);
  }
}

/// Platform-native secure token storage backed by:
/// - iOS Keychain (`SecItemAdd` / `SecItemCopyMatching` / `SecItemDelete`)
/// - Android `MODE_PRIVATE` isolated vault (`lexiread_secure_vault`)
///
/// Automatically migrates any legacy `SharedPreferences` session into the native
/// vault and falls back gracefully to `SharedPreferences` in headless test
/// environments or unsigned simulators where Keychain access returns an OS error.
class SecureTokenStorage implements TokenStorage {
  SecureTokenStorage({
    required SharedPreferences fallbackPrefs,
    MethodChannel? channel,
  }) : _fallback = PrefsTokenStorage(fallbackPrefs),
       _channel = channel ?? const MethodChannel(_channelName);

  static const String _channelName = 'com.lexiread/secure_storage';

  final PrefsTokenStorage _fallback;
  final MethodChannel _channel;
  bool _nativeVaultAvailable = true;

  @override
  String get backendLabel => _nativeVaultAvailable
      ? 'Native Keychain / Private Vault'
      : 'SharedPreferences (Fallback)';

  @override
  Future<StoredAuthSession?> readSession() async {
    try {
      final userId = await _channel.invokeMethod<String>('read', {
        'key': PrefsTokenStorage.kUserIdKey,
      });
      final token = await _channel.invokeMethod<String>('read', {
        'key': PrefsTokenStorage.kTokenKey,
      });
      if (userId != null &&
          userId.isNotEmpty &&
          token != null &&
          token.isNotEmpty) {
        return StoredAuthSession(userId: userId, token: token);
      }
      // Seamless one-time migration from legacy SharedPreferences session
      final legacy = await _fallback.readSession();
      if (legacy != null) {
        await writeSession(userId: legacy.userId, token: legacy.token);
      }
      return legacy;
    } on MissingPluginException {
      _nativeVaultAvailable = false;
      return _fallback.readSession();
    } on PlatformException {
      _nativeVaultAvailable = false;
      return _fallback.readSession();
    }
  }

  @override
  Future<void> writeSession({
    required String userId,
    required String token,
  }) async {
    try {
      await _channel.invokeMethod<bool>('write', {
        'key': PrefsTokenStorage.kUserIdKey,
        'value': userId,
      });
      await _channel.invokeMethod<bool>('write', {
        'key': PrefsTokenStorage.kTokenKey,
        'value': token,
      });
      // Purge any legacy plaintext token from SharedPreferences once stored in vault
      await _fallback.clearSession();
      _nativeVaultAvailable = true;
    } on MissingPluginException {
      _nativeVaultAvailable = false;
      await _fallback.writeSession(userId: userId, token: token);
    } on PlatformException {
      _nativeVaultAvailable = false;
      await _fallback.writeSession(userId: userId, token: token);
    }
  }

  @override
  Future<void> clearSession() async {
    try {
      await _channel.invokeMethod<bool>('delete', {
        'key': PrefsTokenStorage.kUserIdKey,
      });
      await _channel.invokeMethod<bool>('delete', {
        'key': PrefsTokenStorage.kTokenKey,
      });
    } on MissingPluginException {
      _nativeVaultAvailable = false;
    } on PlatformException {
      _nativeVaultAvailable = false;
    }
    await _fallback.clearSession();
  }
}
