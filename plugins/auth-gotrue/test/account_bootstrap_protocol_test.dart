import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_auth_gotrue/openmuse_auth_gotrue.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';

void main() {
  test('bootstrap requires a successful HTTP and business result', () {
    final p = CloudAccountBootstrapProtocol(Uri.parse('https://cloud.test'));
    expect(() => p.verifyResponse(200, '{"code":0}'), returnsNormally);
    for (final result in [
      (500, '{"code":0}'),
      (200, '{"code":1}'),
      (200, '{"code":"0"}'),
      (200, '{}'),
      (200, 'not-json'),
    ]) {
      expect(
        () => p.verifyResponse(result.$1, result.$2),
        throwsA(
          isA<AuthFailure>().having(
            (e) => e.kind,
            'kind',
            AuthFailureKind.bootstrap,
          ),
        ),
      );
    }
    expect(
      () => p.verifyResponse(200, 'x' * (1024 * 1024 + 1)),
      throwsA(isA<AuthFailure>()),
    );
  });
  test('bootstrap endpoint rejects external HTTP and origin overrides', () {
    for (final value in [
      'http://cloud.test',
      'https://user@cloud.test',
      'https://cloud.test/path',
      'https://cloud.test?token=bad',
    ]) {
      expect(
        () => CloudAccountBootstrapProtocol(
          Uri.parse(value),
          allowInsecureLoopback: true,
        ),
        throwsA(isA<AuthFailure>()),
      );
    }
    final p = CloudAccountBootstrapProtocol(
      Uri.parse('http://127.0.0.1:18604'),
      allowInsecureLoopback: true,
    );
    expect(
      p.requestUri('fixture-token').path,
      '/api/user/verify/fixture-token',
    );
  });
  testWidgets(
    'contactless social account shows a channel and stable short ID',
    (tester) async {
      Future<void> show(OpenMuseAuthenticatedIdentity identity) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) =>
                  Text(authIdentityDisplayLabel(context, identity)),
            ),
          ),
        );
      }

      await show(
        const OpenMuseAuthenticatedIdentity(
          subject: '12345678-abcd-1234',
          email: '',
          provider: 'douyin',
        ),
      );
      expect(find.textContaining('12345678'), findsOneWidget);
      expect(find.textContaining('12345678-abcd-1234'), findsNothing);
      expect(find.textContaining('Douyin'), findsOneWidget);
      await show(
        const OpenMuseAuthenticatedIdentity(
          subject: 'subject',
          email: '',
          provider: 'wechat',
          displayName: 'Authorized nickname',
        ),
      );
      expect(find.text('Authorized nickname'), findsOneWidget);
      await show(
        const OpenMuseAuthenticatedIdentity(
          subject: 'subject',
          email: 'user@example.test',
          provider: 'google',
        ),
      );
      expect(find.text('user@example.test'), findsOneWidget);
    },
  );
}
