import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openmuse_auth_gotrue/openmuse_auth_gotrue_web.dart';
import 'package:openmuse_web/auth/browser_account_bootstrap.dart';

GoTrueSession session() => GoTrueSession.fromJson({
  'access_token': 'fixture-token',
  'refresh_token': 'fixture-refresh',
  'expires_in': 3600,
  'user': {
    'id': 'contactless-user',
    'email': '',
    'app_metadata': {'provider': 'douyin_web'},
  },
});

void main() {
  test(
    'browser bootstrap calls the real account contract and verifies its result',
    () async {
      final requests = <http.Request>[];
      final bootstrap = BrowserCloudAccountBootstrapper(
        cloudOrigin: Uri.parse('https://cloud.test'),
        client: MockClient((r) async {
          requests.add(r);
          return http.Response('{"code":0}', 200);
        }),
      );
      addTearDown(bootstrap.close);
      await bootstrap.bootstrap(session());
      expect(requests.single.url.path, '/auth/social/bootstrap');
      expect(requests.single.url.toString(), isNot(contains('fixture-token')));
      expect(requests.single.headers['Authorization'], 'Bearer fixture-token');
      expect(requests.single.method, 'GET');
      expect(requests.single.headers['Accept'], 'application/json');
    },
  );
  test('browser business failure cannot become a completed account', () async {
    final bootstrap = BrowserCloudAccountBootstrapper(
      cloudOrigin: Uri.parse('https://cloud.test'),
      client: MockClient(
        (r) async => http.Response(
          '{"code":1,"message":"private server diagnostic"}',
          200,
        ),
      ),
    );
    addTearDown(bootstrap.close);
    await expectLater(
      bootstrap.bootstrap(session()),
      throwsA(
        isA<AuthFailure>().having(
          (e) => e.kind,
          'kind',
          AuthFailureKind.bootstrap,
        ),
      ),
    );
  });
}
