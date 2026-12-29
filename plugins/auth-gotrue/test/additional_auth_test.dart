import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_auth_gotrue/openmuse_auth_gotrue.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';

final at = DateTime.utc(2026, 12, 3);
GoTrueSession fixture() => GoTrueSession.fromJson({
  'access_token': 'fixture-access',
  'refresh_token': 'fixture-refresh',
  'expires_in': 3600,
  'user': {'id': 'phone-user', 'phone': '8613812345678', 'email': ''},
}, clock: () => at);
const methods = {
  OpenMuseSignInMethod.google,
  OpenMuseSignInMethod.apple,
  OpenMuseSignInMethod.wechat,
  OpenMuseSignInMethod.phone,
};

final class Provider implements GoTrueAuthProvider, GoTrueWebsiteProvider {
  int settingsCalls = 0, exchanges = 0, sends = 0, verifies = 0;
  String? phone, code, verifier;
  final passwordAttempts = <(String, String)>[];
  final emailCodes = <String>[];
  final recoveries = <String>[];

  @override
  Future<void> requestPasswordRecovery(String email) async =>
      recoveries.add(email);

  @override
  Future<void> requestSignInCode(String email) async => emailCodes.add(email);

  Future<GoTrueSettings>? metadata;
  Future<GoTrueSession>? exchange;
  Object? sendError;
  @override
  Future<GoTrueSettings> settings() {
    settingsCalls++;
    return metadata ??
        Future.value(
          const GoTrueSettings(
            emailEnabled: true,
            phoneEnabled: true,
            providers: {'google', 'apple', 'custom:wechat'},
          ),
        );
  }

  @override
  Uri authorizationUri({
    required String provider,
    required Uri redirectTo,
    required String challenge,
  }) => Uri.https('auth.test', '/authorize', {
    'provider': provider,
    'redirect_to': redirectTo.toString(),
    'code_challenge': challenge,
  });
  @override
  Future<GoTrueSession> exchangeAuthorizationCode(
    String code,
    String verifier,
  ) {
    exchanges++;
    this.code = code;
    this.verifier = verifier;
    return exchange ?? Future.value(fixture());
  }

  @override
  Future<void> requestPhoneCode(String phone) async {
    sends++;
    this.phone = phone;
    if (sendError != null) throw sendError!;
  }

  @override
  Future<GoTrueSession> verifyPhoneCode(String phone, String code) async {
    verifies++;
    this.phone = phone;
    this.code = code;
    return fixture();
  }

  @override
  Future<GoTrueSession> signInWithPassword(
    String email,
    String password,
  ) async {
    passwordAttempts.add((email, password));
    return fixture();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

final class Browser implements GoTrueOAuthBrowser {
  Uri? authorization;
  Completer<Uri>? waiting;
  bool hold = false;
  int cancels = 0;
  @override
  Uri get callbackUri => Uri.parse('openmuse-auth://callback/complete');
  @override
  Future<Uri> authenticate(Uri uri) async {
    authorization = uri;
    if (hold) {
      waiting = Completer<Uri>();
      return waiting!.future;
    }
    return Uri.parse(uri.queryParameters['redirect_to']!).replace(
      queryParameters: {
        ...Uri.parse(uri.queryParameters['redirect_to']!).queryParameters,
        'code': 'fixture-code',
      },
    );
  }

  @override
  Future<void> cancel() async {
    cancels++;
  }
}

final class Bootstrap implements CloudAccountBootstrapper {
  int calls = 0;
  Completer<void>? waiting;
  @override
  Future<void> bootstrap(GoTrueSession session) async {
    calls++;
    await waiting?.future;
  }
}

final class SlowStore implements AuthSessionStore {
  final entered = Completer<void>(), release = Completer<void>();
  GoTrueSession? value;
  @override
  Future<void> write(GoTrueSession session) async {
    entered.complete();
    await release.future;
    value = session;
  }

  @override
  Future<GoTrueSession?> read() async => value;
  @override
  Future<void> delete() async {
    value = null;
  }
}

GoTrueAuthenticationController controller(
  Provider provider, {
  Browser? browser,
  AuthSessionStore? store,
  CloudAccountBootstrapper? bootstrap,
  DateTime Function()? clock,
  GoTrueSignInPolicy policy = const GoTrueSignInPolicy(
    methods: methods,
    wechatProvider: 'custom:wechat',
  ),
  void Function()? guard,
}) => GoTrueAuthenticationController(
  provider: provider,
  store: store ?? MemoryAuthSessionStore(),
  oauthBrowser: browser ?? Browser(),
  signInPolicy: policy,
  bootstrapper: bootstrap ?? const NoopCloudAccountBootstrapper(),
  clock: clock ?? () => at,
  networkGuard: guard,
);
Future<void> turn() => Future<void>.delayed(Duration.zero);
void main() {
  for (final method in [
    OpenMuseSignInMethod.wechat,
    OpenMuseSignInMethod.douyin,
  ]) {
    test('${method.name} website uses PKCE without a native SDK', () async {
      final providerName = '${method.name}_web';
      final p = Provider()
        ..metadata = Future.value(
          GoTrueSettings(emailEnabled: true, providers: {providerName}),
        )
        ..exchange = Future.value(
          GoTrueSession.fromJson({
            'access_token': 'fake-website-access',
            'refresh_token': 'fake-website-refresh',
            'expires_in': 3600,
            'user': {
              'id': 'website-user',
              'email': '',
              'app_metadata': {'provider': providerName},
            },
          }, clock: () => at),
        );
      final browser = Browser();
      final store = MemoryAuthSessionStore();
      final bootstrap = Bootstrap();
      final primary = Provider();
      final auth = GoTrueAuthenticationController(
        provider: primary,
        websiteProvider: p,
        clock: () => at,
        oauthBrowser: browser,
        store: store,
        bootstrapper: bootstrap,
        signInPolicy: GoTrueSignInPolicy(
          methods: {method},
          websiteMethods: {method},
        ),
      );
      addTearDown(auth.dispose);
      await auth.prepareSignInMethods();
      expect(auth.signInMethods, {method});
      await auth.signInWithProvider(method);
      expect(browser.authorization!.queryParameters['provider'], providerName);
      expect(
        browser.authorization!.queryParameters['code_challenge'],
        isNotEmpty,
      );
      expect(p.verifier, hasLength(43));
      expect(p.exchanges, 1);
      expect(primary.exchanges, 0);
      expect(primary.settingsCalls, 0);
      expect(bootstrap.calls, 1);
      expect((await store.read())!.user.oauthProvider, method.name);
      expect((await store.read())!.user.email, isEmpty);
      final restored = controller(primary, store: store, bootstrap: bootstrap);
      addTearDown(restored.dispose);
      await restored.restore();
      expect(restored.snapshot.identity?.subject, 'website-user');
      expect(restored.snapshot.identity?.provider, method.name);
      expect(p.exchanges, 1);
      expect(bootstrap.calls, 2);
    });
  }
  test(
    'CN website methods require server approval and stay out of native and overseas policy',
    () async {
      final data = jsonDecode(
        File(
          '../../packages/openmuse_runtime_config/assets/deployments/china.json',
        ).readAsStringSync(),
      )['snapshot'];
      final config = RuntimeConfig.fromJson(data);
      expect(GoTrueSignInPolicy.fromConfig(config).methods, isEmpty);
      final policy = GoTrueSignInPolicy.forWebsite(config);
      expect(
        policy.websiteOrigin(Uri.parse('https://app.test/gotrue')).toString(),
        'https://app.test/auth/social',
      );
      final website = Provider()
        ..metadata = Future.value(
          const GoTrueSettings(
            emailEnabled: true,
            providers: {'douyin_web', 'wechat'},
          ),
        );
      final browser = Browser();
      final auth = GoTrueAuthenticationController(
        provider: Provider(),
        store: MemoryAuthSessionStore(),
        websiteProvider: website,
        oauthBrowser: browser,
        signInPolicy: policy,
      );
      addTearDown(auth.dispose);
      expect(auth.configuredSignInMethods, isEmpty);
      await auth.prepareSignInMethods();
      expect(auth.configuredSignInMethods, {OpenMuseSignInMethod.douyin});
      await auth.signInWithProvider(OpenMuseSignInMethod.wechat);
      expect(browser.authorization, isNull);
      expect(website.exchanges, 0);
      data['settings']['features'] = {'auth.website.douyin.enabled': false};
      expect(
        GoTrueSignInPolicy.forWebsite(
          RuntimeConfig.fromJson(data),
        ).websiteMethods,
        {OpenMuseSignInMethod.wechat},
      );
      data['scope']['dataRegion'] = 'us';
      expect(
        GoTrueSignInPolicy.forWebsite(
          RuntimeConfig.fromJson(data),
        ).websiteMethods,
        isEmpty,
      );
    },
  );
  test('signed feature policy defaults off and restricts phone/WeChat to CN', () {
    final original = jsonDecode(
      File(
        '../../packages/openmuse_i18n/test/fixtures/runtime_config/runtime.json',
      ).readAsStringSync(),
    )['bundle']['snapshot'];
    Map<String, dynamic> snapshot(
      String country, {
      String wechat = 'custom:wechat',
    }) {
      final value = jsonDecode(jsonEncode(original)) as Map<String, dynamic>;
      value['scope']['dataRegion'] = country;
      value['compatibility']['requiredCapabilities'].add('settings.v1');
      value['settings'] = {
        'features': {for (final m in methods) 'auth.${m.name}.enabled': true},
        'parameters': {'auth.wechat.provider': wechat},
      };
      return value;
    }

    expect(
      GoTrueSignInPolicy.fromConfig(RuntimeConfig.fromJson(original)).methods,
      isEmpty,
    );
    expect(
      GoTrueSignInPolicy.fromConfig(
        RuntimeConfig.fromJson(snapshot('cn')),
      ).methods,
      methods,
    );
    expect(
      GoTrueSignInPolicy.fromConfig(
        RuntimeConfig.fromJson(snapshot('us')),
      ).methods,
      {OpenMuseSignInMethod.google, OpenMuseSignInMethod.apple},
    );
    expect(
      GoTrueSignInPolicy.fromConfig(
        RuntimeConfig.fromJson(
          snapshot('cn', wechat: 'https://untrusted.test'),
        ),
      ).methods,
      isNot(contains(OpenMuseSignInMethod.wechat)),
    );
  });
  test('PKCE uses random verifiers and a matching S256 challenge', () {
    final a = GoTruePkceTransaction(
      Uri.parse('https://app.test/auth-callback.html'),
      now: at,
    );
    final b = GoTruePkceTransaction(
      Uri.parse('https://app.test/auth-callback.html'),
      now: at,
    );
    expect(a.verifier.length, inInclusiveRange(43, 128));
    expect(a.verifier, isNot(b.verifier));
    expect(a.nonce, isNot(b.nonce));
    expect(
      a.challenge,
      base64Url
          .encode(sha256.convert(ascii.encode(a.verifier)).bytes)
          .replaceAll('=', ''),
    );
    expect(
      a.consume(
        a.redirectTo.replace(
          queryParameters: {...a.redirectTo.queryParameters, 'code': 'a-code'},
        ),
        now: at,
      ),
      'a-code',
    );
    expect(() => a.consume(a.redirectTo, now: at), throwsA(isA<AuthFailure>()));
  });
  test('PKCE accepts a human authorization completed after four minutes', () {
    final tx = GoTruePkceTransaction(
      Uri.parse('https://app.test/auth-callback.html'),
      now: at,
    );
    expect(
      tx.consume(
        tx.redirectTo.replace(
          queryParameters: {
            ...tx.redirectTo.queryParameters,
            'code': 'fixture-code',
          },
        ),
        now: at.add(const Duration(minutes: 4, seconds: 41)),
      ),
      'fixture-code',
    );
  });
  test('PKCE accepts the empty fragment returned by iOS', () {
    final tx = GoTruePkceTransaction(
      Uri.parse('openmuse-auth://callback/complete'),
      now: at,
    );
    final callback = tx.redirectTo.replace(
      queryParameters: {
        ...tx.redirectTo.queryParameters,
        'code': 'fixture-code',
      },
      fragment: '',
    );
    expect(callback.hasFragment, isTrue);
    expect(callback.fragment, isEmpty);
    expect(
      tx.consume(callback, now: at.add(const Duration(seconds: 205))),
      'fixture-code',
    );
  });
  for (final bad in [
    'origin',
    'path',
    'nonce',
    'duplicate',
    'fragment',
    'expired',
    'future',
    'implicit',
    'extra',
    'userinfo',
  ]) {
    test('PKCE rejects $bad callbacks', () {
      final tx = GoTruePkceTransaction(
        Uri.parse('https://app.test/auth-callback.html'),
        now: at,
      );
      var uri = tx.redirectTo.replace(
        queryParameters: {
          ...tx.redirectTo.queryParameters,
          'code': 'fixture-code',
        },
      );
      switch (bad) {
        case 'origin':
          uri = uri.replace(host: 'other.test');
        case 'path':
          uri = uri.replace(path: '/elsewhere');
        case 'nonce':
          uri = uri.replace(
            queryParameters: {
              'openmuse_state': 'wrong',
              'code': 'fixture-code',
            },
          );
        case 'duplicate':
          uri = uri.replace(query: '${uri.query}&code=second');
        case 'fragment':
          uri = uri.replace(fragment: 'access_token=denied');
        case 'implicit':
          uri = uri.replace(queryParameters: {'openmuse_state': tx.nonce});
        case 'extra':
          uri = uri.replace(query: '${uri.query}&access_token=denied');
        case 'userinfo':
          uri = uri.replace(userInfo: 'someone');
      }
      expect(
        () => tx.consume(
          uri,
          now: bad == 'expired'
              ? at.add(const Duration(minutes: 5, seconds: 1))
              : bad == 'future'
              ? at.subtract(const Duration(seconds: 1))
              : at,
        ),
        throwsA(isA<AuthFailure>()),
      );
    });
  }
  test('phone identity round-trips without manufacturing an email', () {
    final user = fixture().user;
    expect(user.email, '');
    expect(user.phone, '+8613812345678');
    expect(GoTrueSession.fromJson(fixture().toJson()).user.phone, user.phone);
    expect(
      OpenMuseAuthenticatedIdentity(
        subject: user.id,
        email: user.email,
        phone: user.phone,
      ).displayLabel,
      user.phone,
    );
    expect(
      () => GoTrueUser.fromJson({'id': 'u', 'email': '', 'phone': ''}),
      throwsA(isA<AuthFailure>()),
    );
    expect(normalizeChinaPhone('138 1234-5678'), '+8613812345678');
    expect(
      () => normalizeChinaPhone('+1 2025550100'),
      throwsA(isA<AuthFailure>()),
    );
  });
  test('contactless OAuth identity survives storage without a fake email', () {
    final user = GoTrueUser.fromJson({
      'id': 'wechat-subject',
      'email': '',
      'phone': '',
      'app_metadata': {'provider': 'custom:wechat'},
    });
    expect(user.email, '');
    expect(user.phone, isNull);
    expect(user.oauthProvider, 'custom:wechat');
    final restored = GoTrueUser.fromJson(user.toJson());
    expect(restored.oauthProvider, user.oauthProvider);
    final identity = OpenMuseAuthenticatedIdentity(
      subject: user.id,
      email: user.email,
      phone: user.phone,
    );
    expect(identity.contactLabel, isNull);
    expect(identity.displayLabel, user.id);
    for (final metadata in [
      null,
      {'provider': 'email'},
      {'provider': 'https://untrusted.test'},
    ]) {
      expect(
        () => GoTrueUser.fromJson({
          'id': 'u',
          'email': '',
          'app_metadata': metadata,
        }),
        throwsA(isA<AuthFailure>()),
      );
    }
  });
  test(
    'WeChat broker can bootstrap and persist a contactless account',
    () async {
      final p = Provider();
      final store = MemoryAuthSessionStore(), boot = Bootstrap();
      final session = GoTrueSession.fromJson({
        'access_token': 'wechat-access',
        'refresh_token': 'wechat-refresh',
        'expires_in': 3600,
        'user': {
          'id': 'wechat-subject',
          'app_metadata': {'provider': 'custom:wechat'},
        },
      }, clock: () => at);
      p.exchange = Future.value(session);
      final c = controller(p, store: store, bootstrap: boot);
      addTearDown(c.dispose);
      await c.prepareSignInMethods();
      await c.signInWithProvider(OpenMuseSignInMethod.wechat);
      expect(c.snapshot.isAuthenticated, true);
      expect(c.snapshot.identity!.email, '');
      expect(boot.calls, 1);
      expect(
        GoTrueSession.fromJson(
          (await store.read())!.toJson(),
        ).user.oauthProvider,
        'custom:wechat',
      );
    },
  );
  test(
    'capability discovery is opt-in and intersects trusted policy with settings',
    () async {
      final p = Provider();
      final c = controller(p);
      addTearDown(c.dispose);
      expect(p.settingsCalls, 0);
      expect(c.signInMethods, isEmpty);
      await c.prepareSignInMethods();
      expect(c.signInMethods, methods);
      expect(p.settingsCalls, 1);
      final disabled = controller(p, policy: const GoTrueSignInPolicy());
      addTearDown(disabled.dispose);
      await disabled.prepareSignInMethods();
      expect(p.settingsCalls, 1);
      p.metadata = Future.value(
        const GoTrueSettings(emailEnabled: true, providers: {'google'}),
      );
      await c.prepareSignInMethods();
      expect(c.signInMethods, {OpenMuseSignInMethod.google});
    },
  );
  test(
    'discovery guard failure is retryable and does not change email phase',
    () async {
      var allowed = false;
      final p = Provider();
      final c = controller(
        p,
        guard: () {
          if (!allowed) throw StateError('denied');
        },
      );
      addTearDown(c.dispose);
      await c.prepareSignInMethods();
      expect(c.signInMethodsFailed, true);
      expect(p.settingsCalls, 0);
      expect(c.snapshot.phase, OpenMuseAuthenticationPhase.restoring);
      allowed = true;
      await c.prepareSignInMethods();
      expect(c.signInMethodsFailed, false);
    },
  );
  test('canceled discovery cannot replace a newer discovery', () async {
    final p = Provider(),
        old = Completer<GoTrueSettings>(),
        next = Completer<GoTrueSettings>();
    p.metadata = old.future;
    final c = controller(p);
    addTearDown(c.dispose);
    final a = c.prepareSignInMethods();
    await turn();
    c.cancelAlternativeSignIn();
    p.metadata = next.future;
    final b = c.prepareSignInMethods();
    await turn();
    old.complete(
      const GoTrueSettings(emailEnabled: true, providers: {'google'}),
    );
    await a;
    expect(c.discoveringSignInMethods, true);
    next.complete(
      const GoTrueSettings(emailEnabled: true, providers: {'apple'}),
    );
    await b;
    expect(c.signInMethods, {OpenMuseSignInMethod.apple});
  });
  test(
    'social login exchanges a code then bootstraps and persists the shared session',
    () async {
      final p = Provider(),
          b = Browser(),
          s = MemoryAuthSessionStore(),
          boot = Bootstrap();
      final c = controller(p, browser: b, store: s, bootstrap: boot);
      addTearDown(c.dispose);
      await c.prepareSignInMethods();
      await c.signInWithProvider(OpenMuseSignInMethod.google);
      expect(p.exchanges, 1);
      expect(p.code, 'fixture-code');
      expect(p.verifier, isNotEmpty);
      expect(b.authorization!.queryParameters['provider'], 'google');
      expect(boot.calls, 1);
      expect(c.snapshot.identity?.phone, '+8613812345678');
      expect(await s.read(), isNotNull);
    },
  );
  for (final during in [
    'browser',
    'exchange',
    'bootstrap',
    'persistence',
    'dispose',
  ]) {
    test(
      'cancel during $during discards late completion and session',
      () async {
        final p = Provider(), b = Browser(), boot = Bootstrap();
        final memory = MemoryAuthSessionStore();
        final slow = SlowStore();
        final exchange = Completer<GoTrueSession>();
        if (during == 'browser' || during == 'dispose') b.hold = true;
        if (during == 'exchange') p.exchange = exchange.future;
        if (during == 'bootstrap') boot.waiting = Completer<void>();
        final AuthSessionStore store = during == 'persistence' ? slow : memory;
        final c = controller(p, browser: b, store: store, bootstrap: boot);
        await c.prepareSignInMethods();
        final login = c.signInWithProvider(OpenMuseSignInMethod.google);
        await turn();
        if (during == 'persistence') await slow.entered.future;
        if (during == 'dispose')
          c.dispose();
        else
          c.cancelAlternativeSignIn();
        if (b.hold)
          b.waiting!.complete(
            Uri.parse('openmuse-auth://callback/complete?code=late'),
          );
        if (during == 'exchange') exchange.complete(fixture());
        if (during == 'bootstrap') boot.waiting!.complete();
        if (during == 'persistence') slow.release.complete();
        await login;
        expect(c.snapshot.isAuthenticated, false);
        expect(await store.read(), isNull);
        if (during != 'dispose') c.dispose();
      },
    );
  }
  test(
    'SMS requires a matching number, six digits and a non-expired challenge',
    () async {
      var now = at;
      final p = Provider();
      final c = controller(p, clock: () => now);
      addTearDown(c.dispose);
      await c.prepareSignInMethods();
      await c.requestPhoneCode('bad');
      expect(p.sends, 0);
      expect(c.snapshot.failureCode, 'invalid_phone');
      await c.requestPhoneCode('13812345678');
      expect(p.phone, '+8613812345678');
      expect(p.sends, 1);
      await c.requestPhoneCode('13812345678');
      expect(p.sends, 1);
      expect(c.snapshot.failureCode, 'rate_limited');
      await c.verifyPhoneCode('13912345678', '123456');
      expect(p.verifies, 0);
      await c.verifyPhoneCode('13812345678', '12345');
      expect(p.verifies, 0);
      now = at.add(const Duration(minutes: 6));
      await c.verifyPhoneCode('13812345678', '123456');
      expect(p.verifies, 0);
      await c.requestPhoneCode('13812345678');
      await c.verifyPhoneCode('13812345678', '123456');
      expect(p.verifies, 1);
      expect(c.snapshot.isAuthenticated, true);
    },
  );
  test(
    'cancel and change number retain cooldown but invalidate old challenge',
    () async {
      final p = Provider();
      final c = controller(p);
      addTearDown(c.dispose);
      await c.prepareSignInMethods();
      await c.requestPhoneCode('13812345678');
      c.cancelAlternativeSignIn();
      await c.prepareSignInMethods();
      await c.verifyPhoneCode('13812345678', '123456');
      expect(p.verifies, 0);
      await c.requestPhoneCode('13912345678');
      expect(p.sends, 1);
      expect(c.phoneCodeCooldown, const Duration(seconds: 60));
    },
  );
  test(
    'GoTrue HTTP uses PKCE and SMS contracts and parses phone-only sessions',
    () async {
      final requests = <Map<String, Object?>>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        final text = await utf8.decoder.bind(request).join();
        requests.add({
          'path': request.uri.path,
          'query': request.uri.queryParameters,
          'body': text.isEmpty ? null : jsonDecode(text),
        });
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode(request.uri.path == '/otp' ? {} : fixture().toJson()),
        );
        await request.response.close();
      });
      addTearDown(() => server.close(force: true));
      final client = GoTrueHttpClient(
        config: GoTrueClientConfig(
          origin: Uri.parse('http://127.0.0.1:${server.port}'),
          allowInsecureLoopback: true,
        ),
      );
      final uri = client.authorizationUri(
        provider: 'google',
        redirectTo: Uri.parse('openmuse-auth://callback/complete'),
        challenge: 'challenge',
      );
      expect(uri.queryParameters['code_challenge_method'], 's256');
      await client.exchangeAuthorizationCode('code', 'verifier');
      await client.requestPhoneCode('+8613812345678');
      expect(
        (await client.verifyPhoneCode('+8613812345678', '123456')).user.email,
        '',
      );
      expect(requests[0]['query'], {'grant_type': 'pkce'});
      expect(requests[0]['body'], {
        'auth_code': 'code',
        'code_verifier': 'verifier',
      });
      expect(requests[1]['body'], {
        'phone': '+8613812345678',
        'channel': 'sms',
        'create_user': true,
      });
      expect(requests[2]['body'], {
        'phone': '+8613812345678',
        'token': '123456',
        'type': 'sms',
      });
    },
  );
}
