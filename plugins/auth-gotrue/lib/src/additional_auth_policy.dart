import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';
import 'auth_models.dart';

final class GoTrueSignInPolicy {
  const GoTrueSignInPolicy({
    this.methods = const {},
    this.mobileSocialLink = false,
    this.wechatProvider = 'wechat',
    this.websiteMethods = const {},
  });

  /// A mobile installation supplies a local menu. Signed settings can disable
  /// entries, but cannot route a method across service boundaries.
  factory GoTrueSignInPolicy.mobile(
    RuntimeConfig config, {
    required Set<OpenMuseSignInMethod> installed,
  }) {
    final country = (config.json['scope'] as Map)['dataRegion'];
    final flags = config.settings.features;
    final methods = installed.where((method) {
      final domestic = switch (method) {
        OpenMuseSignInMethod.phone ||
        OpenMuseSignInMethod.wechat ||
        OpenMuseSignInMethod.douyin => true,
        OpenMuseSignInMethod.google || OpenMuseSignInMethod.apple => false,
      };
      return domestic == (country == 'cn') &&
          flags['auth.${method.name}.enabled'] != false;
    }).toSet();
    return GoTrueSignInPolicy._validated(
      config,
      methods,
      mobileSocialLink: country == 'cn',
    );
  }
  final bool mobileSocialLink;

  /// Desktop and Web only. The server must also advertise each website
  /// application before it can appear or start a browser transaction.
  factory GoTrueSignInPolicy.forWebsite(RuntimeConfig config) {
    final base = GoTrueSignInPolicy.fromConfig(config);
    if ((config.json['scope'] as Map)['dataRegion'] != 'cn') return base;
    const channels = {OpenMuseSignInMethod.wechat, OpenMuseSignInMethod.douyin};
    final flags = config.settings.features;
    final websites = channels
        .where(
          (m) =>
              (flags['auth.website.${m.name}.enabled'] ??
              flags['auth.${m.name}.enabled'] ??
              true),
        )
        .toSet();
    return GoTrueSignInPolicy(
      methods: Set.unmodifiable({
        ...base.methods.difference(channels),
        ...websites,
      }),
      websiteMethods: Set.unmodifiable(websites),
    );
  }

  final Set<OpenMuseSignInMethod> websiteMethods;

  Uri? websiteOrigin(Uri auth) =>
      websiteMethods.isEmpty ? null : auth.replace(path: '/auth/social');

  factory GoTrueSignInPolicy.fromConfig(RuntimeConfig config) {
    final country = (config.json['scope'] as Map)['dataRegion'];
    final flags = config.settings.features;
    final methods = <OpenMuseSignInMethod>{};
    for (final method in OpenMuseSignInMethod.values) {
      if (flags['auth.${method.name}.enabled'] != true) continue;
      if ((method == OpenMuseSignInMethod.phone ||
              method == OpenMuseSignInMethod.wechat ||
              method == OpenMuseSignInMethod.douyin) &&
          country != 'cn')
        continue;
      methods.add(method);
    }
    return GoTrueSignInPolicy._validated(config, methods);
  }
  factory GoTrueSignInPolicy._validated(
    RuntimeConfig config,
    Set<OpenMuseSignInMethod> methods, {
    bool mobileSocialLink = false,
  }) {
    final wechat = config.settings.parameter<String>(
      'auth.wechat.provider',
      fallback: 'wechat',
    );
    if (!RegExp(r'^(wechat|custom:[a-zA-Z0-9_-]{1,80})$').hasMatch(wechat)) {
      methods.remove(OpenMuseSignInMethod.wechat);
    }
    return GoTrueSignInPolicy(
      methods: Set.unmodifiable(methods),
      wechatProvider: wechat,
      mobileSocialLink: mobileSocialLink,
    );
  }
  final Set<OpenMuseSignInMethod> methods;
  final String wechatProvider;
  String provider(OpenMuseSignInMethod method) => switch (method) {
    OpenMuseSignInMethod.wechat when websiteMethods.contains(method) =>
      'wechat_web',
    OpenMuseSignInMethod.douyin when websiteMethods.contains(method) =>
      'douyin_web',
    OpenMuseSignInMethod.wechat => wechatProvider,
    OpenMuseSignInMethod.douyin => 'douyin',
    OpenMuseSignInMethod.google => 'google',
    OpenMuseSignInMethod.apple => 'apple',
    OpenMuseSignInMethod.phone => throw const AuthFailure(
      AuthFailureKind.unavailable,
      'This sign-in method is unavailable.',
    ),
  };
}

String normalizeChinaPhone(String value) {
  var number = value.trim().replaceAll(RegExp(r'[\s-]'), '');
  if (number.startsWith('+86')) number = number.substring(3);
  if (!RegExp(r'^1[3-9][0-9]{9}$').hasMatch(number)) {
    throw const AuthFailure(
      AuthFailureKind.invalidPhone,
      'Enter a valid +86 mobile number.',
    );
  }
  return '+86$number';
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
