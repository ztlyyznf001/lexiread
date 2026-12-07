import 'dart:convert';

import 'package:crypto/crypto.dart';

class IssuedToken {
  const IssuedToken({required this.token, required this.expiresAt});

  final String token;
  final int expiresAt;
}

class VerifiedTokenPayload {
  const VerifiedTokenPayload({
    required this.userId,
    required this.email,
    required this.displayName,
    required this.issuedAt,
    required this.expiresAt,
    required this.mode,
  });

  final String userId;
  final String email;
  final String displayName;
  final int issuedAt;
  final int expiresAt;
  final String mode;
}

/// Local Mock JWT & Password Hashing utility.
///
/// Format: `base64Url(header).base64Url(payload).base64Url(HMAC-SHA256)`
/// Allows full offline token verification (signature integrity + expiry) on cold
/// start, and uses the exact same JWT structure as the optional Node.js server.
class TokenService {
  static const String _passwordSalt = 'lexiread_offline_salt_v1';
  static const String _jwtSecret = 'lexiread_local_hmac_secret_2026';
  static const Duration defaultTtl = Duration(days: 30);

  static String hashPassword(String rawPassword) {
    final bytes = utf8.encode('$_passwordSalt::$rawPassword');
    return sha256.convert(bytes).toString();
  }

  static bool verifyPassword(String rawPassword, String storedHash) {
    return hashPassword(rawPassword) == storedHash;
  }

  static IssuedToken issueMockJwt({
    required String userId,
    required String email,
    required String displayName,
    String mode = 'offline_mock',
    DateTime? now,
    Duration ttl = defaultTtl,
  }) {
    final issuedAtDt = now ?? DateTime.now();
    final expiresAtDt = issuedAtDt.add(ttl);
    final header = _encodeNoPadding(
      utf8.encode(jsonEncode({'alg': 'HS256', 'typ': 'JWT'})),
    );
    final payload = _encodeNoPadding(
      utf8.encode(
        jsonEncode({
          'sub': userId,
          'email': email,
          'name': displayName,
          'mode': mode,
          'iat': issuedAtDt.millisecondsSinceEpoch,
          'exp': expiresAtDt.millisecondsSinceEpoch,
        }),
      ),
    );
    final signature = _sign('$header.$payload');
    return IssuedToken(
      token: '$header.$payload.$signature',
      expiresAt: expiresAtDt.millisecondsSinceEpoch,
    );
  }

  /// Verifies HMAC-SHA256 signature and expiration timestamp.
  /// Returns null if malformed, tampered, or expired.
  static VerifiedTokenPayload? verifyToken(String token, {DateTime? now}) {
    final parts = token.split('.');
    if (parts.length != 3) return null;
    final expectedSig = _sign('${parts[0]}.${parts[1]}');
    final providedSig = parts[2].replaceAll('=', '');
    if (!_constantTimeEquals(providedSig, expectedSig)) return null;
    try {
      final decoded =
          jsonDecode(
                utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
              )
              as Map<String, dynamic>;
      final exp = decoded['exp'] as int;
      final currentMs = (now ?? DateTime.now()).millisecondsSinceEpoch;
      if (currentMs >= exp) return null;
      return VerifiedTokenPayload(
        userId: decoded['sub'] as String,
        email: decoded['email'] as String,
        displayName: (decoded['name'] as String?) ?? 'Reader',
        issuedAt: (decoded['iat'] as int?) ?? 0,
        expiresAt: exp,
        mode: (decoded['mode'] as String?) ?? 'offline_mock',
      );
    } catch (_) {
      return null;
    }
  }

  static String _sign(String data) {
    final hmac = Hmac(sha256, utf8.encode(_jwtSecret));
    final digest = hmac.convert(utf8.encode(data));
    return _encodeNoPadding(digest.bytes);
  }

  static String _encodeNoPadding(List<int> bytes) {
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    int diff = 0;
    for (int i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }
}
