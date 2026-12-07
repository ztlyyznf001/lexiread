import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../../core/db/app_database.dart';
import '../../core/db/models.dart';
import '../../core/network/network_state.dart';
import 'token_service.dart';

class AuthException implements Exception {
  AuthException(this.message);
  final String message;

  @override
  String toString() => message;
}

class AuthRepository {
  AuthRepository({
    required AppDatabase db,
    required SharedPreferences prefs,
    required NetworkConfigState Function() readNetwork,
    http.Client? httpClient,
  }) : _db = db,
       _prefs = prefs,
       _readNetwork = readNetwork,
       _http = httpClient ?? http.Client();

  static const _kTokenKey = 'lexi_auth_token';
  static const _kUserIdKey = 'lexi_auth_user_id';

  final AppDatabase _db;
  final SharedPreferences _prefs;
  final NetworkConfigState Function() _readNetwork;
  final http.Client _http;
  final _uuid = const Uuid();

  /// Restores persisted auth session on cold start without requiring network.
  Future<AppUser?> restoreSession() async {
    final token = _prefs.getString(_kTokenKey);
    final userId = _prefs.getString(_kUserIdKey);
    if (token == null || token.isEmpty || userId == null || userId.isEmpty) {
      return null;
    }

    final verified = TokenService.verifyToken(token);
    if (verified == null || verified.userId != userId) {
      await _clearPersistedSession();
      return null;
    }

    final db = await _db.database;
    final rows = await db.query(
      'users',
      where: 'id = ?',
      whereArgs: [userId],
      limit: 1,
    );
    if (rows.isEmpty) {
      await _clearPersistedSession();
      return null;
    }
    return AppUser.fromMap(rows.first);
  }

  /// Registers a new account. Uses optional remote server when enabled & online,
  /// otherwise completes fully offline in local SQLite with a signed Mock JWT.
  Future<AppUser> register({
    required String email,
    required String password,
    required String displayName,
  }) async {
    final normalizedEmail = email.trim().toLowerCase();
    final trimmedName = displayName.trim().isEmpty
        ? normalizedEmail.split('@').first
        : displayName.trim();

    if (!_isValidEmail(normalizedEmail)) {
      throw AuthException('请输入有效的邮箱地址');
    }
    if (password.length < 6) {
      throw AuthException('密码长度至少为 6 位');
    }

    final db = await _db.database;
    final existing = await db.query(
      'users',
      where: 'email = ?',
      whereArgs: [normalizedEmail],
      limit: 1,
    );
    if (existing.isNotEmpty) {
      throw AuthException('该邮箱已注册，请直接登录');
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    String userId = 'usr_${_uuid.v4().substring(0, 12)}';
    IssuedToken issued = TokenService.issueMockJwt(
      userId: userId,
      email: normalizedEmail,
      displayName: trimmedName,
    );

    final net = _readNetwork();
    if (!net.isOffline && net.transportMode == SyncTransportMode.localServer) {
      try {
        final resp = await _http
            .post(
              Uri.parse('${net.serverBaseUrl}/api/auth/register'),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({
                'email': normalizedEmail,
                'password': password,
                'display_name': trimmedName,
              }),
            )
            .timeout(const Duration(seconds: 4));
        if (resp.statusCode == 200 || resp.statusCode == 201) {
          final data = jsonDecode(resp.body) as Map<String, dynamic>;
          userId = data['user']['id'] as String;
          issued = IssuedToken(
            token: data['token'] as String,
            expiresAt:
                (data['expires_at'] as int?) ??
                now + TokenService.defaultTtl.inMilliseconds,
          );
        } else if (resp.statusCode == 409) {
          throw AuthException('该邮箱已在服务端注册，请直接登录');
        }
      } on AuthException {
        rethrow;
      } catch (_) {
        // Fallback gracefully to offline-first local registration.
      }
    }

    final userMap = {
      'id': userId,
      'email': normalizedEmail,
      'password_hash': TokenService.hashPassword(password),
      'display_name': trimmedName,
      'access_token': issued.token,
      'token_expires_at': issued.expiresAt,
      'last_login_at': now,
      'created_at': now,
    };

    await db.insert(
      'users',
      userMap,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    await _persistSession(userId, issued.token);
    return AppUser.fromMap(userMap);
  }

  /// Authenticates with email + password and persists session locally.
  Future<AppUser> login({
    required String email,
    required String password,
  }) async {
    final normalizedEmail = email.trim().toLowerCase();
    if (!_isValidEmail(normalizedEmail)) {
      throw AuthException('请输入有效的邮箱地址');
    }
    if (password.isEmpty) {
      throw AuthException('请输入密码');
    }

    final db = await _db.database;
    final now = DateTime.now().millisecondsSinceEpoch;
    final net = _readNetwork();

    // Try remote auth when localServer mode is active & online
    if (!net.isOffline && net.transportMode == SyncTransportMode.localServer) {
      try {
        final resp = await _http
            .post(
              Uri.parse('${net.serverBaseUrl}/api/auth/login'),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({
                'email': normalizedEmail,
                'password': password,
              }),
            )
            .timeout(const Duration(seconds: 4));
        if (resp.statusCode == 200) {
          final data = jsonDecode(resp.body) as Map<String, dynamic>;
          final userJson = data['user'] as Map<String, dynamic>;
          final userId = userJson['id'] as String;
          final displayName = userJson['display_name'] as String;
          final token = data['token'] as String;
          final expiresAt =
              (data['expires_at'] as int?) ??
              now + TokenService.defaultTtl.inMilliseconds;
          final row = {
            'id': userId,
            'email': normalizedEmail,
            'password_hash': TokenService.hashPassword(password),
            'display_name': displayName,
            'access_token': token,
            'token_expires_at': expiresAt,
            'last_login_at': now,
            'created_at': (userJson['created_at'] as int?) ?? now,
          };
          await db.insert(
            'users',
            row,
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
          await _persistSession(userId, token);
          return AppUser.fromMap(row);
        } else if (resp.statusCode == 401) {
          throw AuthException('邮箱或密码不正确');
        }
      } on AuthException {
        rethrow;
      } catch (_) {
        // Gracefully degrade to local offline credential verification.
      }
    }

    final rows = await db.query(
      'users',
      where: 'email = ?',
      whereArgs: [normalizedEmail],
      limit: 1,
    );
    if (rows.isEmpty) {
      throw AuthException('账号不存在，请先注册或使用演示账号');
    }

    final record = rows.first;
    final storedHash = record['password_hash'] as String;
    if (!TokenService.verifyPassword(password, storedHash)) {
      throw AuthException('邮箱或密码不正确');
    }

    final userId = record['id'] as String;
    final displayName = record['display_name'] as String;
    final issued = TokenService.issueMockJwt(
      userId: userId,
      email: normalizedEmail,
      displayName: displayName,
    );

    await db.update(
      'users',
      {
        'access_token': issued.token,
        'token_expires_at': issued.expiresAt,
        'last_login_at': now,
      },
      where: 'id = ?',
      whereArgs: [userId],
    );
    await _persistSession(userId, issued.token);

    return AppUser(
      id: userId,
      email: normalizedEmail,
      displayName: displayName,
      accessToken: issued.token,
      tokenExpiresAt: issued.expiresAt,
      lastLoginAt: now,
      createdAt: record['created_at'] as int,
    );
  }

  Future<void> logout() async {
    await _clearPersistedSession();
  }

  Future<void> _persistSession(String userId, String token) async {
    await _prefs.setString(_kUserIdKey, userId);
    await _prefs.setString(_kTokenKey, token);
  }

  Future<void> _clearPersistedSession() async {
    await _prefs.remove(_kUserIdKey);
    await _prefs.remove(_kTokenKey);
  }

  bool _isValidEmail(String email) {
    return RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email);
  }
}
