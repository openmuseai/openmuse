import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_auth_gotrue/openmuse_auth_gotrue.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'additional_auth_test.dart' as sms;
import 'douyin_auth_test.dart' as native;

class LinkProvider extends native.NativeProvider implements MobileSocialLink {
  String expectedProvider = 'douyin';
  bool linked = false;
  int sends = 0, cancels = 0;
  final result = Completer<GoTrueSession>();

  @override
  Future<({GoTrueSession? session, String? ticket})> startSocialLink(
    String provider,
    String code, {
    String? verifier,
  }) async {
    expect(provider, expectedProvider);
    if (provider == 'wechat') expect(verifier, isNull);
    expect(code, 'callback');
    return linked
        ? (session: sms.fixture(), ticket: null)
        : (session: null, ticket: 'pending');
  }

  @override
  Future<void> sendLinkCode(String ticket, String phone) async {
    expect(ticket, 'pending');
    expect(phone, '+8613812345678');
    sends++;
  }

  @override
  Future<GoTrueSession> finishLink(String ticket, String phone, String code) {
    expect(ticket, 'pending');
    expect(phone, '+8613812345678');
    return result.future;
  }

  @override
  Future<void> cancelLink(String ticket) async {
    cancels++;
  }
}

void main() {
  late LinkProvider provider;
  late GoTrueAuthenticationController auth;
  late MemoryAuthSessionStore store;
  late sms.Bootstrap bootstrap;
  late native.Authorization sdk;
  void init({bool preview = false}) {
    provider = LinkProvider();
    store = MemoryAuthSessionStore();
    bootstrap = sms.Bootstrap();
    sdk = native.Authorization()..waiting.complete('callback');
    auth = GoTrueAuthenticationController(
      provider: provider,
      store: store,
      bootstrapper: bootstrap,
      douyinAuthorization: sdk,
      douyinPreviewWhitelist: preview,
      signInPolicy: const GoTrueSignInPolicy(
        mobileSocialLink: true,
        methods: {OpenMuseSignInMethod.douyin, OpenMuseSignInMethod.phone},
      ),
    );
    addTearDown(auth.dispose);
  }

  test(
    'native WeChat needs phone proof once and then reuses the same account',
    () async {
      final backend = LinkProvider()..expectedProvider = 'wechat';
      final saved = MemoryAuthSessionStore();
      final cloud = sms.Bootstrap();
      GoTrueAuthenticationController launch() {
        final auth = GoTrueAuthenticationController(
          provider: backend,
          store: saved,
          bootstrapper: cloud,
          wechatAuthorization: _WeChat(),
          signInPolicy: const GoTrueSignInPolicy(
            mobileSocialLink: true,
            methods: {OpenMuseSignInMethod.wechat, OpenMuseSignInMethod.phone},
          ),
        );
        addTearDown(auth.dispose);
        return auth;
      }

      final first = launch();
      await first.signInWithProvider(OpenMuseSignInMethod.wechat);
      expect(first.needsSocialPhone, isTrue);
      expect(await saved.read(), isNull);
      await first.requestPhoneCode('13812345678');
      backend.result.complete(sms.fixture());
      await first.verifyPhoneCode('13812345678', '123456');
      expect((await saved.read())?.user.id, sms.fixture().user.id);
      await first.signOut();
      backend.linked = true;
      final next = launch();
      await next.signInWithProvider(OpenMuseSignInMethod.wechat);
      expect(next.needsSocialPhone, isFalse);
      expect((await saved.read())?.user.id, sms.fixture().user.id);
      expect(backend.sends, 1);
      expect(cloud.calls, 2);
    },
  );

  test('domestic mobile ignores the old Douyin preview flag', () async {
    init(preview: true);
    await auth.signInWithProvider(OpenMuseSignInMethod.douyin);
    expect(sdk.calls, 1);
    expect(sdk.preview, isFalse);
    expect(auth.needsSocialPhone, isTrue);
    expect(provider.sends, 0);
  });

  test(
    'domestic social callback cannot bootstrap until phone proof; cancel wins over late completion',
    () async {
      init();
      await auth.signInWithProvider(OpenMuseSignInMethod.douyin);
      expect(auth.needsSocialPhone, isTrue);
      expect(await store.read(), isNull);
      expect(bootstrap.calls, 0);
      await auth.requestPhoneCode('13812345678');
      await auth.requestPhoneCode('13812345678');
      expect(provider.sends, 1);
      final response = auth.verifyPhoneCode('13812345678', '123456');
      auth.cancelAlternativeSignIn();
      provider.result.complete(sms.fixture());
      await response;
      expect(provider.cancels, 1);
      expect(auth.snapshot.isAuthenticated, isFalse);
      expect(bootstrap.calls, 0);
      expect(await store.read(), isNull);
    },
  );
  test(
    'already linked social account reuses the phone subject without OTP',
    () async {
      init();
      provider.linked = true;
      await auth.signInWithProvider(OpenMuseSignInMethod.douyin);
      expect(auth.snapshot.identity?.subject, 'phone-user');
      expect(provider.sends, 0);
      expect(provider.exchanges, 0);
      expect(bootstrap.calls, 1);
    },
  );
  test(
    'WeChat PKCE callback exchanges only through the mobile gate and cannot bootstrap an unlinked session',
    () async {
      final http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => http.close(force: true));
      final ticket = 't' * 43;
      final requests = <String>[];
      var linked = false;
      http.listen((req) async {
        requests.add(req.uri.path);
        expect(req.method, 'POST');
        final body = jsonDecode(await utf8.decoder.bind(req).join());
        final response = <String, dynamic>{};
        if (req.uri.path == '/gotrue/mobile-social/start') {
          expect(body['provider'], 'wechat');
          expect(body['code'], 'fixture-code');
          expect(body['verifier'].length, greaterThanOrEqualTo(43));
          if (!linked) response['ticket'] = ticket;
        } else {
          expect(body['ticket'], ticket);
          expect(body['phone'], '+8613812345678');
          if (req.uri.path.endsWith('/verify')) {
            expect(body['code'], '123456');
            linked = true;
          }
        }
        if (linked)
          response.addAll({...sms.fixture().toJson(), 'linked': true});
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(response));
        await req.response.close();
      });
      final client = GoTrueHttpClient(
        config: GoTrueClientConfig(
          origin: Uri.parse('http://127.0.0.1:${http.port}/gotrue'),
          allowInsecureLoopback: true,
        ),
        clientFactory: () =>
            native.LoopbackHttpOverrides().createHttpClient(null),
      );
      final saved = MemoryAuthSessionStore();
      final cloud = sms.Bootstrap();
      GoTrueAuthenticationController controller() {
        final c = GoTrueAuthenticationController(
          provider: client,
          store: saved,
          bootstrapper: cloud,
          oauthBrowser: sms.Browser(),
          signInPolicy: const GoTrueSignInPolicy(
            mobileSocialLink: true,
            methods: {OpenMuseSignInMethod.wechat, OpenMuseSignInMethod.phone},
          ),
        );
        addTearDown(c.dispose);
        return c;
      }

      final first = controller();
      await first.signInWithProvider(OpenMuseSignInMethod.wechat);
      expect(first.needsSocialPhone, isTrue);
      expect(await saved.read(), isNull);
      expect(cloud.calls, 0);
      await first.requestPhoneCode('13812345678');
      await first.verifyPhoneCode('13812345678', '123456');
      expect(first.snapshot.identity?.subject, 'phone-user');
      await saved.delete();
      final next = controller();
      await next.signInWithProvider(OpenMuseSignInMethod.wechat);
      expect(next.snapshot.identity?.subject, 'phone-user');
      expect(cloud.calls, 2);
      expect(
        requests,
        [
          'start',
          'send',
          'verify',
          'start',
        ].map((s) => '/gotrue/mobile-social/$s').toList(),
      );
    },
  );
  testWidgets('first mobile linking screen submits to the same phone account', (
    tester,
  ) async {
    init();
    await tester.pumpWidget(
      MaterialApp(
        home: OpenMuseLoginScreen(
          authentication: auth,
          mobileLayout: true,
          deferMethodDiscovery: true,
          termsUri: Uri.parse('https://legal.test/terms'),
          privacyUri: Uri.parse('https://legal.test/privacy'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Finder key(String s) => find.byKey(ValueKey('auth.$s'));
    Future<void> tap(String s) async {
      await tester.ensureVisible(key(s));
      await tester.tap(key(s));
      await tester.pumpAndSettle();
    }

    await tap('agreement');
    await tap('provider-douyin');
    expect(auth.needsSocialPhone, true);
    expect(key('phone-number'), findsOneWidget);
    await tester.enterText(key('phone-number'), '13812345678');
    await tester.pumpAndSettle();
    await tap('send-phone-code');
    expect(provider.sends, 1);
    await tester.enterText(key('phone-code'), '123456');
    await tester.pumpAndSettle();
    provider.result.complete(sms.fixture());
    await tap('verify-phone-code');
    expect(auth.snapshot.identity?.subject, 'phone-user');
    expect((await store.read())?.user.id, 'phone-user');
    expect(bootstrap.calls, 1);
    await tester.pumpWidget(const SizedBox());
  });
}

final class _WeChat implements WeChatAuthorization {
  @override
  Future<String> authorize() async => 'callback';
  @override
  Future<void> cancel() async {}
}
