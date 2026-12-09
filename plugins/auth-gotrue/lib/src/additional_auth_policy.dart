import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';
import 'auth_models.dart';

/// Overseas methods. Domestic enablement is delivered by the separate CN PR.
final class GoTrueSignInPolicy {
  const GoTrueSignInPolicy({this.methods = const {}});
  factory GoTrueSignInPolicy.fromConfig(RuntimeConfig config) =>
      GoTrueSignInPolicy(
        methods: Set.unmodifiable({
          for (final method in const [
            OpenMuseSignInMethod.google,
            OpenMuseSignInMethod.apple,
          ])
            if (config.settings.features['auth.${method.name}.enabled'] == true)
              method,
        }),
      );
  final Set<OpenMuseSignInMethod> methods;
  String provider(OpenMuseSignInMethod method) => switch (method) {
    OpenMuseSignInMethod.google => 'google',
    OpenMuseSignInMethod.apple => 'apple',
    _ => throw const AuthFailure(
      AuthFailureKind.unavailable,
      'This sign-in method is unavailable.',
    ),
  };
}

/// In-memory PKCE transaction, bound to one precise callback and a random nonce.
/// The server owns OAuth state; our nonce is preserved inside redirect_to.
final class GoTruePkceTransaction {
  static const maxAgeSeconds = 300;
  static const maxAge = Duration(seconds: maxAgeSeconds);

  GoTruePkceTransaction(Uri callback, {DateTime? now})
    : verifier = _random(32),
      nonce = _random(24),
      createdAt = now ?? DateTime.now() {
    final loopback =
        callback.scheme == 'http' &&
        {'127.0.0.1', 'localhost', '::1'}.contains(callback.host) &&
        callback.hasPort;
    if ((!loopback &&
            callback.scheme != 'https' &&
            callback.scheme != 'openmuse-auth') ||
        callback.host.isEmpty ||
        callback.userInfo.isNotEmpty ||
        callback.hasQuery ||
        callback.hasFragment ||
        callback.path.isEmpty) {
      throw const AuthFailure(
        AuthFailureKind.invalidConfiguration,
        'The sign-in callback is invalid.',
      );
    }
    redirectTo = callback.replace(queryParameters: {'openmuse_state': nonce});
  }
  final String verifier, nonce;
  final DateTime createdAt;
  late final Uri redirectTo;
  bool _consumed = false;
  String get challenge => base64Url
      .encode(sha256.convert(ascii.encode(verifier)).bytes)
      .replaceAll('=', '');
  static String _random(int length) {
    final rng = Random.secure();
    return base64Url
        .encode(List.generate(length, (_) => rng.nextInt(256)))
        .replaceAll('=', '');
  }

  String consume(Uri callback, {DateTime? now}) {
    if (_consumed)
      throw const AuthFailure(
        AuthFailureKind.canceled,
        'The sign-in request is no longer active.',
      );
    _consumed = true;
    final age = (now ?? DateTime.now()).difference(createdAt);
    final values = callback.queryParametersAll;
    if (age.isNegative ||
        age > maxAge ||
        callback.scheme != redirectTo.scheme ||
        callback.host != redirectTo.host ||
        callback.port != redirectTo.port ||
        callback.path != redirectTo.path ||
        callback.userInfo.isNotEmpty ||
        callback.fragment.isNotEmpty ||
        values.values.any((v) => v.length != 1) ||
        values.keys.any(
          (key) => !{
            'code',
            'openmuse_state',
            'error',
            'error_code',
            'error_description',
          }.contains(key),
        ) ||
        callback.queryParameters['openmuse_state'] != nonce) {
      throw const AuthFailure(
        AuthFailureKind.invalidResponse,
        'The sign-in callback could not be verified.',
      );
    }
    if (values.containsKey('error'))
      throw const AuthFailure(
        AuthFailureKind.canceled,
        'Sign-in was canceled or declined.',
      );
    final code = callback.queryParameters['code'];
    if (code == null || !RegExp(r'^[A-Za-z0-9._~-]{1,2048}$').hasMatch(code)) {
      throw const AuthFailure.invalidResponse();
    }
    return code;
  }
}
