import 'dart:convert';
import 'auth_models.dart';

/// Shared account initialization contract, independent of HTTP/platform APIs.
final class CloudAccountBootstrapProtocol {
  CloudAccountBootstrapProtocol(
    Uri origin, {
    bool allowInsecureLoopback = false,
  }) : origin = _validate(origin, allowInsecureLoopback);

  final Uri origin;
  static const maximumResponseBytes = 1024 * 1024;

  static Uri _validate(Uri value, bool allowInsecureLoopback) {
    final loopback = {
      'localhost',
      '127.0.0.1',
      '::1',
      '10.0.2.2',
    }.contains(value.host);
    if (!value.hasScheme ||
        value.host.isEmpty ||
        value.userInfo.isNotEmpty ||
        value.hasQuery ||
        value.hasFragment ||
        (value.path.isNotEmpty && value.path != '/') ||
        (value.scheme != 'https' &&
            !(allowInsecureLoopback && value.scheme == 'http' && loopback))) {
      throw const AuthFailure(
        AuthFailureKind.invalidConfiguration,
        'The account workspace endpoint is invalid.',
      );
    }
    return value.replace(path: '');
  }

  static bool isWebsiteAccount(GoTrueSession session) =>
      const {'wechat', 'douyin'}.contains(session.user.oauthProvider);

  Uri get websiteUri => origin.resolve('/auth/social/bootstrap');

  Uri requestUri(String accessToken) => origin.replace(
    path: '/api/user/verify/${Uri.encodeComponent(accessToken)}',
  );

  void verifyResponse(int status, String body) {
    const failed = AuthFailure(
      AuthFailureKind.bootstrap,
      'The account workspace could not be initialized.',
    );
    if (status < 200 ||
        status >= 300 ||
        utf8.encode(body).length > maximumResponseBytes)
      throw failed;
    try {
      final value = jsonDecode(body);
      if (value is! Map || value['code'] is! num || value['code'] != 0) {
        throw failed;
      }
    } on FormatException {
      throw failed;
    }
  }
}
