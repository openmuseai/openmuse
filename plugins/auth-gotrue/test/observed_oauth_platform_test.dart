import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_web_auth_2_platform_interface/flutter_web_auth_2_platform_interface.dart';

import 'support/observed_oauth_platform.dart';

final class _Platform extends FlutterWebAuth2Platform {
  _Platform(this.result);
  final Future<String> Function() result;

  @override
  Future<String> authenticate({
    required String url,
    required String callbackUrlScheme,
    required Map<String, dynamic> options,
  }) => result();
}

void main() {
  final authorization = Uri.https('example.test', '/authorize', {
    'redirect_to':
        'openmuse-auth://callback/complete?openmuse_state=private-nonce',
  }).toString();

  for (final code in ['CANCELED', 'private-error-content']) {
    test('OAuth failure observation redacts $code', () async {
      final events = <Map<String, Object?>>[];
      final failure = PlatformException(
        code: code,
        message: 'private-message',
        details: {'code': 'private-code', 'token': 'private-token'},
      );
      final observed = ObservedOAuthPlatform(
        delegate: _Platform(() async => throw failure),
        observe: events.add,
      );
      await expectLater(
        observed.authenticate(
          url: authorization,
          callbackUrlScheme: 'openmuse-auth',
          options: {},
        ),
        throwsA(same(failure)),
      );
      expect(events.single['platformReturnedError'], isTrue);
      expect(
        events.single['platformErrorCode'],
        code == 'CANCELED' ? 'CANCELED' : 'unrecognized',
      );
      expect(jsonEncode(events), isNot(contains('private-')));
    });
  }

  test('OAuth success observation contains callback shape only', () async {
    final events = <Map<String, Object?>>[];
    const callback =
        'openmuse-auth://callback/complete?code=private-code&openmuse_state=private-nonce';
    final observed = ObservedOAuthPlatform(
      delegate: _Platform(() async => callback),
      observe: events.add,
    );
    expect(
      await observed.authenticate(
        url: authorization,
        callbackUrlScheme: 'openmuse-auth',
        options: {},
      ),
      callback,
    );
    expect(events.single['nonceMatches'], isTrue);
    expect(events.single['hasNonEmptyCode'], isTrue);
    expect(jsonEncode(events), isNot(contains('private-')));
  });
}
