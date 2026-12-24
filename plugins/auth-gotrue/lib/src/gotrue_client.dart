import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'auth_models.dart';
import 'auth_ports.dart';

typedef AuthHttpClientFactory = HttpClient Function();

final class GoTrueClientConfig {
  GoTrueClientConfig({required Uri origin, this.allowInsecureLoopback = false})
    : origin = _validateOrigin(origin, allowInsecureLoopback);

  final Uri origin;
  final bool allowInsecureLoopback;

  static Uri _validateOrigin(Uri value, bool allowInsecureLoopback) {
    final segments = value.pathSegments.where((item) => item.isNotEmpty);
    final safePrefix =
        segments.every(
          (item) => RegExp(r'^[A-Za-z0-9._~-]+$').hasMatch(item),
        ) &&
        !value.path.contains('..');
    if (!value.hasScheme ||
        value.host.isEmpty ||
        value.userInfo.isNotEmpty ||
        value.hasQuery ||
        value.hasFragment ||
        !safePrefix) {
      throw const AuthFailure(
        AuthFailureKind.invalidConfiguration,
        'The authentication endpoint is invalid.',
      );
    }
    final path = segments.isEmpty ? '' : '/${segments.join('/')}';
    if (value.scheme == 'https') {
      return value.replace(path: path);
    }
    final loopback =
        value.host == 'localhost' ||
        value.host == '127.0.0.1' ||
        value.host == '::1' ||
        value.host == '10.0.2.2';
    if (value.scheme != 'http' || !allowInsecureLoopback || !loopback) {
      throw const AuthFailure(
        AuthFailureKind.invalidConfiguration,
        'The authentication endpoint must use HTTPS.',
      );
    }
    return value.replace(path: path);
  }
}

final class GoTrueHttpClient
    implements
        GoTrueAuthProvider,
        GoTrueWebsiteProvider,
        GoTrueDouyinProvider,
        MobileSocialLink {
  GoTrueHttpClient({
    required GoTrueClientConfig config,
    this.networkGuard,
    AuthHttpClientFactory? clientFactory,
    DateTime Function()? clock,
    Duration requestTimeout = const Duration(seconds: 20),
  }) : _origin = config.origin,
       _clientFactory = clientFactory ?? HttpClient.new,
       _clock = clock ?? DateTime.now,
       _requestTimeout = requestTimeout;

  final Uri _origin;
  final void Function()? networkGuard;
  final AuthHttpClientFactory _clientFactory;
  final DateTime Function() _clock;
  final Duration _requestTimeout;

  @override
  Future<GoTrueSignUpResult> signUp(String email, String password) async {
    final result = await _jsonRequest(
      'POST',
      '/signup',
      body: {'email': email.trim(), 'password': password},
    );
    if (result['access_token'] is String) {
      final session = GoTrueSession.fromJson(result, clock: _clock);
      return GoTrueSignUpResult(user: session.user, session: session);
    }
    return GoTrueSignUpResult(user: GoTrueUser.fromJson(result));
  }

  @override
  Future<GoTrueSession> verifySignUpCode(String email, String code) =>
      _verifyCode(email, code, 'signup');

  @override
  Future<void> resendSignUpCode(String email) async {
    await _jsonRequest(
      'POST',
      '/resend',
      body: {'type': 'signup', 'email': email.trim()},
      acceptEmpty: true,
    );
  }

  @override
  Future<void> requestPasswordRecovery(String email) async {
    await _jsonRequest(
      'POST',
      '/recover',
      body: {'email': email.trim()},
      acceptEmpty: true,
    );
  }

  @override
  Future<GoTrueSession> verifyRecoveryCode(String email, String code) =>
      _verifyCode(email, code, 'recovery');

  @override
  Future<void> updatePassword(String accessToken, String password) async {
    await _jsonRequest(
      'PUT',
      '/user',
      accessToken: accessToken,
      body: {'password': password},
    );
  }

  Future<GoTrueSession> _verifyCode(
    String email,
    String code,
    String type,
  ) async {
    final result = await _jsonRequest(
      'POST',
      '/verify',
      body: {'type': type, 'email': email.trim(), 'token': code.trim()},
      invalidCredentialsOnUnauthorized: true,
    );
    return GoTrueSession.fromJson(result, clock: _clock);
  }

  @override
  Future<GoTrueSession> signInWithPassword(
    String email,
    String password,
  ) async {
    final result = await _jsonRequest(
      'POST',
      '/token',
      query: {'grant_type': 'password'},
      body: {'email': email.trim(), 'password': password},
      invalidCredentialsOnUnauthorized: true,
    );
    return GoTrueSession.fromJson(result, clock: _clock);
  }

  @override
  Future<void> requestSignInCode(String email) async {
    await _jsonRequest(
      'POST',
      '/otp',
      body: {'email': email.trim(), 'create_user': false},
      acceptEmpty: true,
    );
  }

  @override
  Future<GoTrueSession> signInWithCode(String email, String code) async {
    final result = await _jsonRequest(
      'POST',
      '/verify',
      body: {'type': 'email', 'email': email.trim(), 'token': code.trim()},
      invalidCredentialsOnUnauthorized: true,
    );
    return GoTrueSession.fromJson(result, clock: _clock);
  }

  @override
  Future<GoTrueSession> refresh(String refreshToken) async {
    try {
      final result = await _jsonRequest(
        'POST',
        '/token',
        query: {'grant_type': 'refresh_token'},
        body: {'refresh_token': refreshToken},
      );
      return GoTrueSession.fromJson(result, clock: _clock);
    } on AuthFailure catch (error) {
      if (error.statusCode == 400 || error.statusCode == 401) {
        throw const AuthFailure.sessionExpired();
      }
      rethrow;
    }
  }

  @override
  Future<GoTrueUser> currentUser(String accessToken) async =>
      GoTrueUser.fromJson(
        await _jsonRequest('GET', '/user', accessToken: accessToken),
      );

  @override
  Future<void> logout(String accessToken) async {
    await _jsonRequest(
      'POST',
      '/logout',
      // GoTrue defaults to global revocation. Signing out of this client must
      // keep the user's paired desktops and other devices signed in.
      query: {'scope': 'local'},
      accessToken: accessToken,
      acceptEmpty: true,
    );
  }

  @override
  Future<GoTrueSettings> settings() async =>
      GoTrueSettings.fromJson(await _jsonRequest('GET', '/settings'));

  @override
  Uri authorizationUri({
    required String provider,
    required Uri redirectTo,
    required String challenge,
  }) {
    checkAuthNetwork(networkGuard);
    return _origin.replace(
      path: '${_origin.path}/authorize',
      queryParameters: {
        'provider': provider,
        'redirect_to': redirectTo.toString(),
        'code_challenge': challenge,
        'code_challenge_method': 's256',
      },
    );
  }

  @override
  Future<GoTrueSession> exchangeAuthorizationCode(
    String code,
    String verifier,
  ) async => GoTrueSession.fromJson(
    await _jsonRequest(
      'POST',
      '/token',
      query: {'grant_type': 'pkce'},
      body: {'auth_code': code, 'code_verifier': verifier},
    ),
    clock: _clock,
  );

  @override
  Future<GoTrueSession> exchangeDouyinCode(String code) async {
    if (!RegExp(r'^[A-Za-z0-9._~-]{1,2048}$').hasMatch(code)) {
      throw const AuthFailure.invalidResponse();
    }
    return GoTrueSession.fromJson(
      await _jsonRequest(
        'POST',
        '/token',
        query: {'grant_type': 'douyin'},
        body: {'code': code},
      ),
      clock: _clock,
    );
  }

  @override
  Future<void> requestPhoneCode(String phone) async {
    await _jsonRequest(
      'POST',
      '/otp',
      body: {'phone': phone, 'channel': 'sms', 'create_user': true},
      acceptEmpty: true,
    );
  }

  @override
  Future<GoTrueSession> verifyPhoneCode(String phone, String code) async =>
      GoTrueSession.fromJson(
        await _jsonRequest(
          'POST',
          '/verify',
          body: {'phone': phone, 'token': code, 'type': 'sms'},
          invalidCredentialsOnUnauthorized: true,
        ),
        clock: _clock,
      );

  @override
  Future<({GoTrueSession? session, String? ticket})> startSocialLink(
    String provider,
    String code, {
    String? verifier,
  }) async {
    final data = await _jsonRequest(
      'POST',
      '/mobile-social/start',
      body: {
        'provider': provider,
        'code': code,
        if (verifier != null) 'verifier': verifier,
      },
    );
    final ticket = data['ticket'];
    if (ticket is String &&
        RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(ticket) &&
        data.length == 1)
      return (session: null, ticket: ticket);
    if (data['linked'] != true || ticket != null)
      throw const AuthFailure.invalidResponse();
    return (session: GoTrueSession.fromJson(data, clock: _clock), ticket: null);
  }

  @override
  Future<void> sendLinkCode(String ticket, String phone) async {
    await _jsonRequest(
      'POST',
      '/mobile-social/send',
      body: {'ticket': ticket, 'phone': phone},
    );
  }

  @override
  Future<GoTrueSession> finishLink(
    String ticket,
    String phone,
    String code,
  ) async {
    final data = await _jsonRequest(
      'POST',
      '/mobile-social/verify',
      body: {'ticket': ticket, 'phone': phone, 'code': code},
    );
    final session = GoTrueSession.fromJson(data, clock: _clock);
    if (data['linked'] != true || session.user.phone != phone)
      throw const AuthFailure.invalidResponse();
    return session;
  }

  @override
  Future<void> cancelLink(String ticket) async {
    await _jsonRequest(
      'POST',
      '/mobile-social/cancel',
      body: {'ticket': ticket},
    );
  }

  Future<Map<String, Object?>> _jsonRequest(
    String method,
    String path, {
    Map<String, String>? query,
    Map<String, Object?>? body,
    String? accessToken,
    bool acceptEmpty = false,
    bool invalidCredentialsOnUnauthorized = false,
  }) async {
    checkAuthNetwork(networkGuard);
    final client = _clientFactory();
    client.connectionTimeout = const Duration(seconds: 15);
    try {
      final suffix = path.startsWith('/') ? path : '/$path';
      final uri = _origin.replace(
        path: '${_origin.path}$suffix',
        queryParameters: query,
      );
      final request = await client
          .openUrl(method, uri)
          .timeout(_requestTimeout);
      checkAuthNetwork(networkGuard);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (accessToken != null) {
        request.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer $accessToken',
        );
      }
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(body));
      }
      final response = await request.close().timeout(_requestTimeout);
      final responseText = await utf8.decoder
          .bind(response)
          .join()
          .timeout(_requestTimeout);
      debugPrint(
        'OpenMuse auth: $method $path status=${response.statusCode} bytes=${responseText.length}',
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        if (response.statusCode == 429) {
          throw const AuthFailure(
            AuthFailureKind.rateLimited,
            'Too many requests. Please wait and try again.',
          );
        }
        String? errorCode;
        try {
          final errorBody = jsonDecode(responseText);
          if (errorBody is Map) {
            errorCode = (errorBody['error_code'] ?? errorBody['error'])
                ?.toString();
          }
        } on FormatException {
          // Server response text is never shown to the user or logged.
        }
        if (errorCode == 'user_already_exists' || errorCode == 'email_exists') {
          throw const AuthFailure(
            AuthFailureKind.accountExists,
            'An account already exists for this email.',
          );
        }
        if (errorCode == 'weak_password') {
          throw const AuthFailure(
            AuthFailureKind.weakPassword,
            'Please choose a stronger password.',
          );
        }
        if (path.startsWith('/mobile-social/') && response.statusCode == 409) {
          throw const AuthFailure(
            AuthFailureKind.socialConflict,
            'Account link requires review.',
          );
        }
        if ((path == '/verify' || path == '/mobile-social/verify') &&
            (response.statusCode == 400 ||
                response.statusCode == 401 ||
                response.statusCode == 403 ||
                response.statusCode == 422)) {
          throw const AuthFailure(
            AuthFailureKind.invalidCode,
            'The code is invalid or has expired.',
          );
        }
        if (invalidCredentialsOnUnauthorized &&
            (response.statusCode == 400 || response.statusCode == 401) &&
            (errorCode == 'invalid_credentials' ||
                errorCode == 'invalid_grant')) {
          throw const AuthFailure.invalidCredentials();
        }
        throw AuthFailure(
          AuthFailureKind.server,
          'The authentication service rejected the request.',
          statusCode: response.statusCode,
        );
      }
      if (responseText.trim().isEmpty && acceptEmpty) return const {};
      try {
        final decoded = jsonDecode(responseText);
        if (decoded is! Map) throw const AuthFailure.invalidResponse();
        return decoded.cast<String, Object?>();
      } on FormatException {
        throw const AuthFailure.invalidResponse();
      }
    } on AuthFailure {
      rethrow;
    } on SocketException {
      throw const AuthFailure(
        AuthFailureKind.network,
        'Cannot reach the authentication service.',
      );
    } on HttpException {
      throw const AuthFailure(
        AuthFailureKind.network,
        'Cannot reach the authentication service.',
      );
    } on TlsException {
      throw const AuthFailure(
        AuthFailureKind.network,
        'Cannot reach the authentication service.',
      );
    } on TimeoutException {
      throw const AuthFailure(
        AuthFailureKind.network,
        'The authentication service timed out.',
      );
    } finally {
      client.close(force: true);
    }
  }
}
