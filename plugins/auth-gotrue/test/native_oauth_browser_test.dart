import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_web_auth_2_platform_interface/flutter_web_auth_2_platform_interface.dart';
import 'package:openmuse_auth_gotrue/openmuse_auth_gotrue.dart';

final class PlatformAuth extends FlutterWebAuth2Platform {
  final pending = Completer<String>();
  Map<String, dynamic>? options;
  String? scheme;
  int clears = 0;
  @override
  Future<String> authenticate({
    required String url,
    required String callbackUrlScheme,
    required Map<String, dynamic> options,
  }) {
    this.options = options;
    scheme = callbackUrlScheme;
    return pending.future;
  }

  @override
  Future<void> clearAllDanglingCalls() async {
    clears++;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final available = !(Platform.isLinux || Platform.isWindows);
  test('native adapter uses OS auth and releases it on success', () async {
    final old = FlutterWebAuth2Platform.instance, fake = PlatformAuth();
    FlutterWebAuth2Platform.instance = fake;
    addTearDown(() => FlutterWebAuth2Platform.instance = old);
    final browser = NativeGoTrueOAuthBrowser();
    final future = browser.authenticate(
      Uri.parse(
        'https://auth.test/authorize?redirect_to=openmuse-auth%3A%2F%2Fcallback%2Fcomplete',
      ),
    );
    fake.pending.complete('openmuse-auth://callback/complete?code=fixture');
    expect((await future).queryParameters['code'], 'fixture');
    expect(fake.scheme, 'openmuse-auth');
    expect(fake.options!['useWebview'], false);
    expect(fake.options!['preferEphemeral'], true);
    expect(fake.options!['timeout'], 300);
    expect(fake.clears, greaterThanOrEqualTo(1));
  }, skip: !available);
  test(
    'callback waits for application return before delivering its code',
    () async {
      final old = FlutterWebAuth2Platform.instance, fake = PlatformAuth();
      FlutterWebAuth2Platform.instance = fake;
      addTearDown(() => FlutterWebAuth2Platform.instance = old);
      final returning = Completer<void>(), returned = Completer<void>();
      final browser = NativeGoTrueOAuthBrowser(
        returnToApplication: () {
          returning.complete();
          return returned.future;
        },
      );
      var delivered = false;
      final result = browser
          .authenticate(
            Uri.parse(
              'https://auth.test/authorize?redirect_to=openmuse-auth%3A%2F%2Fcallback%2Fcomplete',
            ),
          )
          .then((value) {
            delivered = true;
            return value;
          });
      fake.pending.complete('openmuse-auth://callback/complete?code=fixture');
      await returning.future;
      expect(delivered, isFalse);
      returned.complete();
      expect((await result).queryParameters['code'], 'fixture');
      expect(fake.clears, 1);
    },
    skip: !available,
  );
  test(
    'canceling during application return discards the callback and cleans once',
    () async {
      final old = FlutterWebAuth2Platform.instance, fake = PlatformAuth();
      FlutterWebAuth2Platform.instance = fake;
      addTearDown(() => FlutterWebAuth2Platform.instance = old);
      final returning = Completer<void>(), returned = Completer<void>();
      final browser = NativeGoTrueOAuthBrowser(
        returnToApplication: () {
          returning.complete();
          return returned.future;
        },
      );
      final result = browser.authenticate(
        Uri.parse(
          'https://auth.test/authorize?redirect_to=openmuse-auth%3A%2F%2Fcallback%2Fcomplete',
        ),
      );
      final rejected = expectLater(
        result,
        throwsA(
          isA<AuthFailure>().having(
            (e) => e.kind,
            'kind',
            AuthFailureKind.canceled,
          ),
        ),
      );
      fake.pending.complete('openmuse-auth://callback/complete?code=fixture');
      await returning.future;
      await browser.cancel();
      await rejected;
      returned.complete();
      await Future<void>.delayed(Duration.zero);
      expect(fake.clears, 1);
    },
    skip: !available,
  );
  test(
    'failed application return does not deliver the authorization code',
    () async {
      final old = FlutterWebAuth2Platform.instance, fake = PlatformAuth();
      FlutterWebAuth2Platform.instance = fake;
      addTearDown(() => FlutterWebAuth2Platform.instance = old);
      final browser = NativeGoTrueOAuthBrowser(
        returnToApplication: () async {
          throw PlatformException(code: 'ACTIVITY_NOT_FOUND');
        },
      );
      final result = browser.authenticate(
        Uri.parse(
          'https://auth.test/authorize?redirect_to=openmuse-auth%3A%2F%2Fcallback%2Fcomplete',
        ),
      );
      final rejected = expectLater(
        result,
        throwsA(
          isA<AuthFailure>().having(
            (e) => e.kind,
            'kind',
            AuthFailureKind.unavailable,
          ),
        ),
      );
      fake.pending.complete('openmuse-auth://callback/complete?code=fixture');
      await rejected;
      expect(fake.clears, 1);
    },
    skip: !available,
  );
  test(
    'native cancellation rejects late platform completion and can be retried',
    () async {
      final old = FlutterWebAuth2Platform.instance, fake = PlatformAuth();
      FlutterWebAuth2Platform.instance = fake;
      addTearDown(() => FlutterWebAuth2Platform.instance = old);
      final browser = NativeGoTrueOAuthBrowser();
      final future = browser.authenticate(
        Uri.parse(
          'https://auth.test/authorize?redirect_to=openmuse-auth%3A%2F%2Fcallback%2Fcomplete',
        ),
      );
      final rejected = expectLater(
        future,
        throwsA(
          isA<AuthFailure>().having(
            (e) => e.kind,
            'kind',
            AuthFailureKind.canceled,
          ),
        ),
      );
      await browser.cancel();
      await rejected;
      expect(fake.clears, 1);
      fake.pending.complete('openmuse-auth://callback/complete?code=late');
      final next = PlatformAuth();
      FlutterWebAuth2Platform.instance = next;
      final retry = browser.authenticate(
        Uri.parse(
          'https://auth.test/authorize?redirect_to=openmuse-auth%3A%2F%2Fcallback%2Fcomplete',
        ),
      );
      next.pending.completeError(PlatformException(code: 'CANCELED'));
      await expectLater(retry, throwsA(isA<AuthFailure>()));
    },
    skip: !available,
  );
}
