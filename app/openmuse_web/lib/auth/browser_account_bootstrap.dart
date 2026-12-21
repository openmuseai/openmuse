import 'package:http/http.dart' as http;
import 'package:openmuse_auth_gotrue/openmuse_auth_gotrue_web.dart';

/// Browser HTTP adapter for the shared account initialization contract.
final class BrowserCloudAccountBootstrapper
    implements CloudAccountBootstrapper {
  BrowserCloudAccountBootstrapper({
    required Uri cloudOrigin,
    bool allowInsecureLoopback = false,
    this.networkGuard,
    http.Client? client,
  }) : _protocol = CloudAccountBootstrapProtocol(
         cloudOrigin,
         allowInsecureLoopback: allowInsecureLoopback,
       ),
       _client = client ?? http.Client();

  final CloudAccountBootstrapProtocol _protocol;
  final http.Client _client;
  final void Function()? networkGuard;

  @override
  Future<void> bootstrap(GoTrueSession session) async {
    if (!CloudAccountBootstrapProtocol.isWebsiteAccount(session)) {
      return;
    }
    checkAuthNetwork(networkGuard);
    try {
      final response = await _client
          .get(
            _protocol.websiteUri,
            headers: {
              'Accept': 'application/json',
              'Authorization': 'Bearer ${session.accessToken}',
            },
          )
          .timeout(const Duration(seconds: 20));
      checkAuthNetwork(networkGuard);
      _protocol.verifyResponse(response.statusCode, response.body);
    } on AuthFailure {
      rethrow;
    } on Object {
      throw const AuthFailure(
        AuthFailureKind.network,
        'Cannot reach the account workspace service.',
      );
    }
  }

  void close() => _client.close();
}
