import 'package:flutter/foundation.dart';

@immutable
final class GoTrueUser {
  const GoTrueUser({
    required this.id,
    required this.email,
    this.phone,
    this.oauthProvider,
    this.displayName,
  });

  factory GoTrueUser.fromJson(Map<String, Object?> json) {
    final id = json['id'];
    final email = json['email'];
    final phone = json['phone'];
    // Only GoTrue's server-owned provider metadata can admit a contactless
    // OAuth identity. This marker grants no authorization and survives storage.
    final metadata = json['app_metadata'];
    String? oauthProvider;
    if (metadata is Map) {
      final providers = metadata['providers'];
      for (final candidate in [
        metadata['provider'],
        if (providers is List) ...providers,
      ]) {
        if (candidate is String &&
            RegExp(
              r'^(google|apple|wechat|douyin|wechat_web|douyin_web|custom:[a-zA-Z0-9_-]{1,80})$',
            ).hasMatch(candidate)) {
          oauthProvider = switch (candidate) {
            'douyin_web' => 'douyin',
            'wechat_web' => 'wechat',
            _ => candidate,
          };
          break;
        }
      }
    }
    final hasEmail = email is String && email.isNotEmpty;
    final hasPhone =
        phone is String && RegExp(r'^\+?[1-9][0-9]{6,14}$').hasMatch(phone);
    if (id is! String ||
        id.isEmpty ||
        (!hasEmail && !hasPhone && oauthProvider == null) ||
        email != null && email is! String ||
        phone != null && phone is! String) {
      throw const AuthFailure.invalidResponse();
    }
    return GoTrueUser(
      id: id,
      email: hasEmail ? email : '',
      phone: hasPhone ? (phone.startsWith('+') ? phone : '+$phone') : null,
      oauthProvider: oauthProvider,
      displayName: _profileName(json['user_metadata']),
    );
  }

  final String id;
  final String email;
  final String? phone, oauthProvider, displayName;

  static String? _profileName(Object? value) {
    if (value is! Map) return null;
    for (final key in ['full_name', 'name', 'nickname']) {
      final name = value[key];
      if (name is String &&
          name.trim().isNotEmpty &&
          name.runes.length <= 128 &&
          !RegExp(r'[\x00-\x1f\x7f]').hasMatch(name)) {
        return name.trim();
      }
    }
    return null;
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'email': email,
    if (phone != null) 'phone': phone,
    if (oauthProvider != null) 'app_metadata': {'provider': oauthProvider},
    if (displayName != null) 'user_metadata': {'full_name': displayName},
  };
}

@immutable
final class GoTrueSession {
  const GoTrueSession({
    required this.accessToken,
    required this.refreshToken,
    required this.expiresAt,
    required this.user,
  });

  factory GoTrueSession.fromJson(
    Map<String, Object?> json, {
    DateTime Function()? clock,
  }) {
    final accessToken = json['access_token'];
    final refreshToken = json['refresh_token'];
    final user = json['user'];
    if (accessToken is! String ||
        accessToken.isEmpty ||
        refreshToken is! String ||
        refreshToken.isEmpty ||
        user is! Map) {
      throw const AuthFailure.invalidResponse();
    }

    final now = (clock ?? DateTime.now)().toUtc();
    final expiresAtValue = json['expires_at'];
    final expiresInValue = json['expires_in'];
    final DateTime expiresAt;
    if (expiresAtValue is num && expiresAtValue.toInt() > 0) {
      expiresAt = DateTime.fromMillisecondsSinceEpoch(
        expiresAtValue.toInt() * 1000,
        isUtc: true,
      );
    } else if (expiresInValue is num && expiresInValue.toInt() > 0) {
      expiresAt = now.add(Duration(seconds: expiresInValue.toInt()));
    } else {
      throw const AuthFailure.invalidResponse();
    }

    return GoTrueSession(
      accessToken: accessToken,
      refreshToken: refreshToken,
      expiresAt: expiresAt,
      user: GoTrueUser.fromJson(user.cast<String, Object?>()),
    );
  }

  final String accessToken;
  final String refreshToken;
  final DateTime expiresAt;
  final GoTrueUser user;

  Map<String, Object?> toJson() => {
    'access_token': accessToken,
    'refresh_token': refreshToken,
    'expires_at': expiresAt.toUtc().millisecondsSinceEpoch ~/ 1000,
    'user': user.toJson(),
  };
}

/// GoTrue returns a user without tokens when email confirmation is required.
final class GoTrueSignUpResult {
  const GoTrueSignUpResult({required this.user, this.session});

  final GoTrueUser user;
  final GoTrueSession? session;
}

enum AuthFailureKind {
  invalidCredentials,
  invalidPhone,
  network,
  server,
  invalidResponse,
  sessionExpired,
  bootstrap,
  invalidConfiguration,
  invalidCode,
  accountExists,
  socialConflict,
  weakPassword,
  rateLimited,
  sessionStorage,
  unavailable,
  canceled,
}

final class AuthFailure implements Exception {
  const AuthFailure(this.kind, this.safeMessage, {this.statusCode});

  const AuthFailure.invalidCredentials()
    : this(
        AuthFailureKind.invalidCredentials,
        'The email or password is incorrect.',
      );

  const AuthFailure.invalidResponse()
    : this(
        AuthFailureKind.invalidResponse,
        'The authentication service returned an invalid response.',
      );

  const AuthFailure.sessionExpired()
    : this(
        AuthFailureKind.sessionExpired,
        'Your session has expired. Please sign in again.',
      );

  final AuthFailureKind kind;
  final String safeMessage;
  final int? statusCode;

  String get code => switch (kind) {
    AuthFailureKind.invalidCredentials => 'invalid_credentials',
    AuthFailureKind.invalidPhone => 'invalid_phone',
    AuthFailureKind.network => 'network',
    AuthFailureKind.server => 'server',
    AuthFailureKind.invalidResponse => 'invalid_response',
    AuthFailureKind.sessionExpired => 'session_expired',
    AuthFailureKind.bootstrap => 'bootstrap',
    AuthFailureKind.invalidConfiguration => 'invalid_configuration',
    AuthFailureKind.invalidCode => 'invalid_code',
    AuthFailureKind.accountExists => 'account_exists',
    AuthFailureKind.socialConflict => 'social_conflict',
    AuthFailureKind.weakPassword => 'weak_password',
    AuthFailureKind.rateLimited => 'rate_limited',
    AuthFailureKind.sessionStorage => 'session_storage',
    AuthFailureKind.unavailable => 'auth_unavailable',
    AuthFailureKind.canceled => 'auth_canceled',
  };

  @override
  String toString() => 'AuthFailure($code, statusCode: $statusCode)';
}

@immutable
final class GoTrueSettings {
  const GoTrueSettings({
    required this.emailEnabled,
    required this.providers,
    this.phoneEnabled = false,
  });
  factory GoTrueSettings.fromJson(Map<String, Object?> data) {
    final external = data['external'];
    final values = external is Map ? external : const <String, Object?>{};
    return GoTrueSettings(
      emailEnabled: (values['email'] ?? data['email']) != false,
      phoneEnabled: (values['phone'] ?? data['phone']) == true,
      providers: Set.unmodifiable(
        values.entries
            .where(
              (entry) =>
                  entry.value == true &&
                  !{'email', 'phone'}.contains(entry.key),
            )
            .map((entry) => entry.key.toString()),
      ),
    );
  }
  final bool emailEnabled;
  final bool phoneEnabled;
  final Set<String> providers;
}

/// Map runtime policy failures to a stable auth code without dropping a session.
void checkAuthNetwork(void Function()? guard) {
  try {
    guard?.call();
  } catch (_) {
    throw const AuthFailure(
      AuthFailureKind.invalidConfiguration,
      'The network configuration is unavailable. Refresh configuration to reconnect.',
    );
  }
}
