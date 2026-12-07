import 'dart:convert';
import 'dart:async';
import 'dart:js_interop';
import 'package:web/web.dart' as web;
import 'package:openmuse_web/auth/browser_oauth.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openmuse_auth_gotrue/openmuse_auth_gotrue_web.dart';
import 'package:openmuse_web/auth/browser_auth.dart';

void main() {
  test(
    'browser PKCE adapter preserves contracts and sends no domestic requests',
    () async {
      final bodies = <Map<String, dynamic>>[];
      final provider = BrowserGoTrueProvider(
        origin: Uri.parse('https://auth.test/gotrue'),
        client: MockClient((request) async {
          bodies.add({
            'path': request.url.path,
            'query': request.url.queryParameters,
            'body': request.body.isEmpty ? null : jsonDecode(request.body),
          });
          return http.Response(
            jsonEncode(
              request.url.path.endsWith('/settings')
                  ? {
                      'external': {
                        'phone': true,
                        'google': true,
                        'apple': false,
                        'email': true,
                      },
                    }
                  : request.url.path.endsWith('/otp')
                  ? {}
                  : {
                      'access_token': 'fixture',
                      'refresh_token': 'refresh',
                      'expires_in': 3600,
                      'user': {
                        'id': 'p',
                        'phone': '8613812345678',
                        'email': '',
                      },
                    },
            ),
            200,
          );
        }),
      );
      addTearDown(provider.close);
      final settings = await provider.settings();
      expect(settings.phoneEnabled, true);
      expect(settings.providers, {'google'});
      final url = provider.authorizationUri(
        provider: 'google',
        redirectTo: Uri.parse('https://app.test/auth-callback.html'),
        challenge: 'challenge',
      );
      expect(url.queryParameters['code_challenge_method'], 's256');
      await provider.exchangeAuthorizationCode('one-use-code', 'verifier');
      await expectLater(
        provider.requestPhoneCode('+8613812345678'),
        throwsA(isA<AuthFailure>()),
      );
      await expectLater(
        provider.verifyPhoneCode('+8613812345678', '123456'),
        throwsA(isA<AuthFailure>()),
      );
      expect(bodies, hasLength(2));
      expect(bodies[1]['query'], {'grant_type': 'pkce'});
      expect(bodies[1]['body'], {
        'auth_code': 'one-use-code',
        'code_verifier': 'verifier',
      });
    },
  );
  test(
    'popup ignores forged origin/source, accepts same-origin callback and closes',
    () async {
      final popup = web.window.open('about:blank', '_blank')!;
      final browser = BrowserGoTrueOAuthBrowser(openWindow: (_) => popup);
      var complete = false;
      final future = browser
          .authenticate(Uri.parse('https://auth.test/authorize'))
          .then((uri) {
            complete = true;
            return uri;
          });
      final callback = browser.callbackUri.replace(
        queryParameters: {'code': 'fixture', 'openmuse_state': 'fixture-state'},
      );
      void send(String origin, web.Window source, String value) =>
          web.window.dispatchEvent(
            web.MessageEvent(
              'message',
              web.MessageEventInit(
                origin: origin,
                source: source,
                data: value.toJS,
              ),
            ),
          );
      send('https://other.test', popup, 'openmuse.oauth:$callback');
      send(browser.callbackUri.origin, web.window, 'openmuse.oauth:$callback');
      send(
        browser.callbackUri.origin,
        popup,
        'openmuse.oauth:openmuse-auth://bad/path',
      );
      await Future<void>.delayed(Duration.zero);
      expect(complete, false);
      send(browser.callbackUri.origin, popup, 'openmuse.oauth:$callback');
      expect(await future, callback);
      expect(popup.closed, true);
    },
  );
  test('popup block, close and cancellation fail safely', () async {
    final blocked = BrowserGoTrueOAuthBrowser(openWindow: (_) => null);
    await expectLater(
      blocked.authenticate(Uri.parse('https://auth.test/authorize')),
      throwsA(isA<AuthFailure>()),
    );
    final popup = web.window.open('about:blank', '_blank')!;
    final browser = BrowserGoTrueOAuthBrowser(openWindow: (_) => popup);
    final future = browser.authenticate(
      Uri.parse('https://auth.test/authorize'),
    );
    final failure = expectLater(future, throwsA(isA<AuthFailure>()));
    await browser.cancel();
    await failure;
    expect(popup.closed, true);
    final second = web.window.open('about:blank', '_blank')!;
    final closeBrowser = BrowserGoTrueOAuthBrowser(openWindow: (_) => second);
    final closed = closeBrowser.authenticate(
      Uri.parse('https://auth.test/authorize'),
    );
    final closedFailure = expectLater(closed, throwsA(isA<AuthFailure>()));
    second.close();
    await closedFailure;
  });
  test('Web callback follows base href and rejects a foreign origin', () {
    final existing = web.document.querySelector('base') as web.HTMLBaseElement?;
    final base =
        existing ?? (web.document.createElement('base') as web.HTMLBaseElement);
    final previous = base.getAttribute('href');
    if (existing == null) web.document.head!.append(base);
    try {
      base.href = '${Uri.base.origin}/cn/app/';
      expect(
        BrowserGoTrueOAuthBrowser().callbackUri.path,
        '/cn/app/auth-callback.html',
      );
      base.href = 'https://untrusted.test/app/';
      expect(
        () => BrowserGoTrueOAuthBrowser().callbackUri,
        throwsA(isA<AuthFailure>()),
      );
    } finally {
      if (existing == null) {
        base.remove();
      } else if (previous == null) {
        base.removeAttribute('href');
      } else {
        base.setAttribute('href', previous);
      }
    }
  });
  test('browser sign-out only revokes the current session', () async {
    final provider = BrowserGoTrueProvider(
      origin: Uri.parse('https://auth.example.test/gotrue'),
      client: MockClient((request) async {
        expect(request.method, 'POST');
        expect(request.url.path, '/gotrue/logout');
        expect(request.url.queryParameters, {'scope': 'local'});
        expect(request.headers['Authorization'], 'Bearer browser-access');
        return http.Response('', 204);
      }),
    );
    await provider.logout('browser-access');
  });

  test('deployment-specific browser session stores remain isolated', () async {
    const first = BrowserAuthSessionStore(key: 'openmuse.config-test.first');
    const second = BrowserAuthSessionStore(key: 'openmuse.config-test.second');
    addTearDown(() async {
      await first.delete();
      await second.delete();
    });
    await second.delete();
    final session = GoTrueSession.fromJson({
      'access_token': 'first-access',
      'refresh_token': 'first-refresh',
      'expires_in': 3600,
      'user': {'id': 'first-user', 'email': 'first@example.test'},
    });
    await first.write(session);
    expect((await first.read())?.user.id, 'first-user');
    expect(await second.read(), isNull);
  });

  test('browser adapter uses the shared GoTrue password contract', () async {
    final provider = BrowserGoTrueProvider(
      origin: Uri.parse('https://auth.example.test/gotrue'),
      client: MockClient((request) async {
        expect(request.method, 'POST');
        expect(request.url.path, '/gotrue/token');
        expect(request.url.queryParameters['grant_type'], 'password');
        expect(jsonDecode(request.body), {
          'email': 'person@example.test',
          'password': 'fixture-secret',
        });
        return http.Response(
          jsonEncode({
            'access_token': 'access',
            'refresh_token': 'refresh',
            'expires_in': 3600,
            'user': {'id': 'person', 'email': 'person@example.test'},
          }),
          200,
        );
      }),
    );
    final session = await provider.signInWithPassword(
      ' person@example.test ',
      'fixture-secret',
    );
    expect(session.user.id, 'person');
    expect(session.accessToken, 'access');
  });

  test(
    'browser signup confirms the emailed code before a session exists',
    () async {
      final requests = <String>[];
      final provider = BrowserGoTrueProvider(
        origin: Uri.parse('https://auth.example.test/gotrue'),
        client: MockClient((request) async {
          requests.add(request.url.path);
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          if (request.url.path == '/gotrue/signup') {
            expect(body, {
              'email': 'new@example.test',
              'password': 'fixture-secret',
            });
            return http.Response(
              jsonEncode({'id': 'new-user', 'email': 'new@example.test'}),
              200,
            );
          }
          expect(request.url.path, '/gotrue/verify');
          expect(body, {
            'type': 'signup',
            'email': 'new@example.test',
            'token': '123456',
          });
          return http.Response(
            jsonEncode({
              'access_token': 'access',
              'refresh_token': 'refresh',
              'expires_in': 3600,
              'user': {'id': 'new-user', 'email': 'new@example.test'},
            }),
            200,
          );
        }),
      );

      final signup = await provider.signUp(
        ' new@example.test ',
        'fixture-secret',
      );
      expect(signup.session, isNull);
      final session = await provider.verifySignUpCode(
        'new@example.test',
        '123456',
      );
      expect(session.user.id, 'new-user');
      expect(requests, ['/gotrue/signup', '/gotrue/verify']);
    },
  );

  test(
    'server failures stay distinguishable from invalid credentials',
    () async {
      final provider = BrowserGoTrueProvider(
        origin: Uri.parse('https://auth.example.test/gotrue'),
        client: MockClient(
          (_) async => http.Response('upstream unavailable', 504),
        ),
      );
      await expectLater(
        provider.signInWithPassword('person@example.test', 'fixture-secret'),
        throwsA(
          isA<AuthFailure>()
              .having((error) => error.kind, 'kind', AuthFailureKind.server)
              .having((error) => error.statusCode, 'status', 504),
        ),
      );
    },
  );

  test('expired email code is reported as invalid code', () async {
    final provider = BrowserGoTrueProvider(
      origin: Uri.parse('https://auth.example.test/gotrue'),
      client: MockClient(
        (_) async =>
            http.Response(jsonEncode({'error_code': 'otp_expired'}), 403),
      ),
    );
    await expectLater(
      provider.signInWithCode('person@example.test', '000000'),
      throwsA(
        isA<AuthFailure>().having(
          (error) => error.kind,
          'kind',
          AuthFailureKind.invalidCode,
        ),
      ),
    );
  });
}
