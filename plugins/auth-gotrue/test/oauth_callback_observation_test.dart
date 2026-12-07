import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_web_auth_2_platform_interface/flutter_web_auth_2_platform_interface.dart';

import 'support/observed_oauth_platform.dart';

void main() {
  for (final fragment in ['', '#', '#private-fragment']) {
    test(
      'OS callback observation preserves the result with fragment $fragment',
      () async {
        const nonce = 'private-test-nonce';
        const code = 'private-test-code';
        final returned =
            'openmuse-auth://callback/complete?openmuse_state=$nonce&code=$code$fragment';
        Map<String, Object?>? captured;
        final platform = ObservedOAuthPlatform(
          delegate: _RealAdapterStandIn(returned),
          observe: (value) => captured = value,
        );
        final result = await platform.authenticate(
          url: Uri.https('auth.test', '/authorize', {
            'redirect_to':
                'openmuse-auth://callback/complete?openmuse_state=$nonce',
          }).toString(),
          callbackUrlScheme: 'openmuse-auth',
          options: const {},
        );
        expect(result, returned);
        expect(captured!['nonceMatches'], isTrue);
        expect(captured!['hasFragment'], fragment.isNotEmpty);
        expect(captured!['fragmentIsEmpty'], fragment != '#private-fragment');
        expect(jsonEncode(captured), isNot(contains(nonce)));
        expect(jsonEncode(captured), isNot(contains(code)));
        expect(jsonEncode(captured), isNot(contains('private-fragment')));
      },
    );
  }
}

final class _RealAdapterStandIn extends FlutterWebAuth2Platform {
  _RealAdapterStandIn(this.value);
  final String value;

  @override
  Future<String> authenticate({
    required String url,
    required String callbackUrlScheme,
    required Map<String, dynamic> options,
  }) async => value;
}
