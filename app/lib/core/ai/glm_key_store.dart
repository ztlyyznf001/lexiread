import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Stores optional developer/personal Zhipu GLM API credentials securely in the
/// native iOS Keychain / Android Private Vault (`com.lexiread/secure_storage`),
/// falling back cleanly to `SharedPreferences` in headless unit/widget tests.
///
/// Production builds should prefer the Node.js BFF proxy (`ZHIPU_API_KEY` env var);
/// this local Keychain slot exists for zero-server single-device debugging.
class GlmKeyStore {
  GlmKeyStore({required SharedPreferences prefs, MethodChannel? secureChannel})
    : _prefs = prefs,
      _channel = secureChannel ?? const MethodChannel(_kSecureChannel);

  static const String _kSecureChannel = 'com.lexiread/secure_storage';
  static const String _kApiKeySlot = 'lexi_glm_api_key';
  static const String _kModelPref = 'lexi_glm_model';
  static const String _kBaseUrlPref = 'lexi_glm_base_url';

  static const String defaultModel = 'glm-4-flash';
  static const String defaultBaseUrl =
      'https://open.bigmodel.cn/api/paas/v4/chat/completions';

  static const List<String> recommendedModels = [
    'glm-4-flash',
    'glm-4.5-flash',
    'glm-4-air',
    'glm-4-plus',
  ];

  final SharedPreferences _prefs;
  final MethodChannel _channel;
  bool _nativeVaultAvailable = true;

  bool get usingNativeVault => _nativeVaultAvailable;
  String get model => _prefs.getString(_kModelPref) ?? defaultModel;
  String get baseUrl => _prefs.getString(_kBaseUrlPref) ?? defaultBaseUrl;

  Future<void> setModel(String nextModel) async {
    final clean = nextModel.trim();
    if (clean.isEmpty) return;
    await _prefs.setString(_kModelPref, clean);
  }

  Future<void> setBaseUrl(String nextUrl) async {
    final clean = nextUrl.trim();
    if (clean.isEmpty) return;
    await _prefs.setString(_kBaseUrlPref, clean);
  }

  Future<String?> readApiKey() async {
    try {
      final key = await _channel.invokeMethod<String>('read', {
        'key': _kApiKeySlot,
      });
      if (key != null && key.trim().isNotEmpty) {
        return key.trim();
      }
      return _prefs.getString(_kApiKeySlot);
    } on MissingPluginException {
      _nativeVaultAvailable = false;
      return _prefs.getString(_kApiKeySlot);
    } on PlatformException {
      _nativeVaultAvailable = false;
      return _prefs.getString(_kApiKeySlot);
    } on FlutterError {
      _nativeVaultAvailable = false;
      return _prefs.getString(_kApiKeySlot);
    }
  }

  Future<void> saveApiKey(String rawKey) async {
    final clean = rawKey.trim();
    if (clean.isEmpty) {
      await clearApiKey();
      return;
    }
    try {
      await _channel.invokeMethod<bool>('write', {
        'key': _kApiKeySlot,
        'value': clean,
      });
      await _prefs.remove(_kApiKeySlot);
      _nativeVaultAvailable = true;
    } on MissingPluginException {
      _nativeVaultAvailable = false;
      await _prefs.setString(_kApiKeySlot, clean);
    } on PlatformException {
      _nativeVaultAvailable = false;
      await _prefs.setString(_kApiKeySlot, clean);
    } on FlutterError {
      _nativeVaultAvailable = false;
      await _prefs.setString(_kApiKeySlot, clean);
    }
  }

  Future<void> clearApiKey() async {
    try {
      await _channel.invokeMethod<bool>('delete', {'key': _kApiKeySlot});
    } on MissingPluginException {
      _nativeVaultAvailable = false;
    } on PlatformException {
      _nativeVaultAvailable = false;
    } on FlutterError {
      _nativeVaultAvailable = false;
    }
    await _prefs.remove(_kApiKeySlot);
  }

  static String maskKey(String? key) {
    if (key == null || key.trim().isEmpty) return '未配置';
    final k = key.trim();
    if (k.length <= 8) return '****';
    return '${k.substring(0, 4)}••••${k.substring(k.length - 4)}';
  }
}
