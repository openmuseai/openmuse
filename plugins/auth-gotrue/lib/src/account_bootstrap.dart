import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'auth_models.dart';
import 'auth_ports.dart';
import 'gotrue_client.dart';
import 'account_bootstrap_protocol.dart';

/// Creates the AppFlowy account row and default workspace after GoTrue accepts
/// the credential. GoTrue admin signup does not do this by itself.
final class AppFlowyAccountBootstrapper implements CloudAccountBootstrapper {
  AppFlowyAccountBootstrapper({
    required Uri cloudOrigin,
    this.networkGuard,
    this.websiteSignIn = false,
    Uri? websiteBootstrapOrigin,
    bool allowInsecureLoopback = false,
    AuthHttpClientFactory? clientFactory,
  }) : _protocol = CloudAccountBootstrapProtocol(
         cloudOrigin,
         allowInsecureLoopback: allowInsecureLoopback,
       ),
       _websiteProtocol = CloudAccountBootstrapProtocol(
         websiteBootstrapOrigin ?? cloudOrigin,
         allowInsecureLoopback: allowInsecureLoopback,
       ),
       _clientFactory = clientFactory ?? HttpClient.new;

  final CloudAccountBootstrapProtocol _protocol;
  final CloudAccountBootstrapProtocol _websiteProtocol;
  final bool websiteSignIn;
  final void Function()? networkGuard;
  final AuthHttpClientFactory _clientFactory;

  @override
  Future<void> bootstrap(GoTrueSession session) async {
    checkAuthNetwork(networkGuard);
    final client = _clientFactory();
    client.connectionTimeout = const Duration(seconds: 15);
    try {
      final website =
          websiteSignIn &&
          CloudAccountBootstrapProtocol.isWebsiteAccount(session);
      final uri = website
          ? _websiteProtocol.websiteUri
          : _protocol.requestUri(session.accessToken);
      final request = await client.getUrl(uri);
      request.followRedirects = false;
      if (website) {
        request.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer ${session.accessToken}',
        );
      }
      checkAuthNetwork(networkGuard);
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final response = await request.close().timeout(
        const Duration(seconds: 20),
      );
      final responseText = await utf8.decoder.bind(response).join();
      _protocol.verifyResponse(response.statusCode, responseText);
    } on AuthFailure {
      rethrow;
    } on FormatException {
      throw const AuthFailure(
        AuthFailureKind.bootstrap,
        'The account workspace could not be initialized.',
      );
    } on SocketException {
      throw const AuthFailure(
        AuthFailureKind.network,
        'Cannot reach the account workspace service.',
      );
    } on HttpException {
      throw const AuthFailure(
        AuthFailureKind.network,
        'Cannot reach the account workspace service.',
      );
    } on TlsException {
      throw const AuthFailure(
        AuthFailureKind.network,
        'Cannot reach the account workspace service.',
      );
    } on TimeoutException {
      throw const AuthFailure(
        AuthFailureKind.network,
        'The account workspace service timed out.',
      );
    } finally {
      client.close(force: true);
    }
  }
}
