import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'auth_models.dart';
import 'auth_ports.dart';

abstract interface class SecureValueStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

final class FlutterSecureValueStore implements SecureValueStore {
  const FlutterSecureValueStore({
    FlutterSecureStorage storage = const FlutterSecureStorage(),
  }) : _storage = storage;

  /// Uses the modern data-protection Keychain on macOS.
  ///
  /// The legacy login Keychain can synchronously wait for an access prompt
  /// while Flutter's plugin call is running on the platform thread. That
  /// stalls the Dart isolate as well, leaving the Desktop gateway listening
  /// but unable to answer requests. The data-protection Keychain fails fast
  /// when signing/entitlements are invalid and does not block application
  /// startup behind an invisible prompt.
  FlutterSecureValueStore.macOsCompatible({
    String accountName = 'flutter_secure_storage_service',
  }) : _storage = FlutterSecureStorage(
         mOptions: MacOsOptions(
           useDataProtectionKeyChain: true,
           accountName: accountName,
         ),
       );

  final FlutterSecureStorage _storage;

  @override
  Future<void> delete(String key) => _storage.delete(key: key);

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);
}

final class SecureAuthSessionStore implements AuthSessionStore, LogoutJournal {
  const SecureAuthSessionStore({
    required SecureValueStore values,
    this.logoutIntent,
    this.key = 'openmuse.auth.gotrue.session.v1',
  }) : _values = values;

  final SecureValueStore _values;
  final String key;
  final File? logoutIntent;

  // Use only as a local equality key. GoTrue keeps session_id stable across
  // token rotation. Never trust decoded claims for authentication.
  String _fingerprint(String token) {
    var id = token;
    final parts = token.split('.');
    if (parts.length == 3) {
      try {
        final payload = utf8.decode(
          base64Url.decode(base64Url.normalize(parts[1])),
        );
        if (jsonDecode(payload) case {
          'session_id': final String sid,
        } when sid.isNotEmpty) {
          id = sid;
        }
      } on FormatException {
        // Opaque access token.
      }
    }
    return sha256.convert(utf8.encode(id)).toString();
  }

  @override
  void recordLogoutIntent(GoTrueSession session) {
    // Android may kill the process before the secure-storage platform call.
    // Keep the last fingerprint even after delete (preferences flush async).
    // A new login has a different session id.
    try {
      logoutIntent?.writeAsStringSync(
        _fingerprint(session.accessToken),
        flush: true,
      );
    } on FileSystemException {
      // Continue with the encrypted logout journal and online revocation.
    }
  }

  bool _interrupted(String token) {
    final file = logoutIntent;
    return file != null &&
        file.existsSync() &&
        file.readAsStringSync() == _fingerprint(token);
  }

  // Replace the active session in one secure-store write. No refresh token,
  // user profile or recoverable login is retained while revocation is pending.
  @override
  Future<void> markForLogout(GoTrueSession session) => _values.write(
    key,
    jsonEncode({
      'pending_logout': session.accessToken,
      'until': session.expiresAt.toUtc().toIso8601String(),
    }),
  );

  @override
  Future<({String token, DateTime expires})?> pendingLogout() async {
    final encoded = await _values.read(key);
    if (encoded == null) return null;
    try {
      final data = jsonDecode(encoded);
      if (data case {
        'pending_logout': final String token,
        'until': final String until,
      }) {
        return (token: token, expires: DateTime.parse(until));
      }
      if (data case {
        'access_token': final String token,
        'expires_at': final num seconds,
      } when _interrupted(token)) {
        return (
          token: token,
          expires: DateTime.fromMillisecondsSinceEpoch(
            seconds.toInt() * 1000,
            isUtc: true,
          ),
        );
      }
    } on FormatException {
      // read() handles malformed sessions.
    }
    return null;
  }

  @override
  Future<GoTrueSession?> read() async {
    final encoded = await _values.read(key);
    if (encoded == null) return null;
    try {
      final decoded = jsonDecode(encoded);
      if (decoded is! Map) throw const FormatException();
      if (decoded.containsKey('pending_logout')) return null;
      final session = GoTrueSession.fromJson(decoded.cast<String, Object?>());
      return _interrupted(session.accessToken) ? null : session;
    } on FileSystemException {
      rethrow;
    } catch (_) {
      await _values.delete(key);
      return null;
    }
  }

  @override
  Future<void> write(GoTrueSession session) =>
      _values.write(key, jsonEncode(session.toJson()));

  @override
  Future<void> delete() => _values.delete(key);
}
