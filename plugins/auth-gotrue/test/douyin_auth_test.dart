import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_auth_gotrue/openmuse_auth_gotrue.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';

GoTrueSession session() => GoTrueSession.fromJson({
  'access_token': 'fixture-access',
  'refresh_token': 'fixture-refresh',
  'expires_in': 3600,
  'user': {
    'id': 'douyin-user',
    'app_metadata': {'provider': 'douyin'},
    'user_metadata': {'full_name': 'Test nickname'},
  },
});

class NativeProvider
    implements
        GoTrueAuthProvider,
        GoTrueAlternativeProvider,
        GoTrueDouyinProvider {
  int exchanges = 0;
  int settingsCalls = 0;
  String? code;
  @override
  Future<GoTrueSettings> settings() async {
    settingsCalls++;
    return const GoTrueSettings(emailEnabled: true, providers: {'douyin'});
  }

  @override
  Future<GoTrueSession> exchangeDouyinCode(String value) async {
    exchanges++;
    code = value;
    return session();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class Authorization implements DouyinAuthorization {
  int calls = 0, cancels = 0;
  final waiting = Completer<String>();
  bool preview = false;
  @override
  Future<String> authorize({bool joinPreviewWhitelist = false}) {
    calls++;
    preview = joinPreviewWhitelist;
    return waiting.future;
  }

  @override
  Future<void> cancel() async {
    cancels++;
  }
}

class LoopbackHttpOverrides extends HttpOverrides {}

void main() {
  test(
    'social profile survives session storage and never becomes a contact',
    () {
      final value = session().toJson();
      (value['user'] as Map)['user_metadata'] = {'full_name': '测试昵称'};
      final restored = GoTrueSession.fromJson(
        GoTrueSession.fromJson(value).toJson(),
      );
      expect(restored.user.displayName, '测试昵称');
      expect(restored.user.email, isEmpty);
      expect(restored.user.phone, isNull);
      expect(restored.user.oauthProvider, 'douyin');
      (value['user'] as Map)['user_metadata'] = {'full_name': 'bad\nprofile'};
      expect(GoTrueSession.fromJson(value).user.displayName, isNull);
    },
  );
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/douyin');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  test(
    'Douyin defaults off and is enabled only by domestic signed configuration',
    () {
      final original = jsonDecode(
        File(
          '../../packages/openmuse_i18n/test/fixtures/runtime_config/runtime.json',
        ).readAsStringSync(),
      )['bundle']['snapshot'];
      expect(
        GoTrueSignInPolicy.fromConfig(RuntimeConfig.fromJson(original)).methods,
        isEmpty,
      );
      for (final country in ['cn', 'us']) {
        final value = jsonDecode(jsonEncode(original)) as Map<String, dynamic>;
        value['scope']['dataRegion'] = country;
        value['compatibility']['requiredCapabilities'].add('settings.v1');
        value['settings'] = {
          'features': {'auth.douyin.enabled': true},
          'parameters': <String, Object?>{},
        };
        expect(
          GoTrueSignInPolicy.fromConfig(
            RuntimeConfig.fromJson(value),
          ).methods.contains(OpenMuseSignInMethod.douyin),
          country == 'cn',
        );
      }
    },
  );
  testWidgets(
    'store mobile defers discovery and cancels without another request',
    (tester) async {
      final provider = NativeProvider(), sdk = Authorization();
      final auth = GoTrueAuthenticationController(
        provider: provider,
        store: MemoryAuthSessionStore(),
        douyinAuthorization: sdk,
        signInPolicy: const GoTrueSignInPolicy(
          methods: {OpenMuseSignInMethod.douyin},
        ),
      );
      addTearDown(auth.dispose);
      const channel = String.fromEnvironment('OPENMUSE_DISTRIBUTION_CHANNEL');
      const storeBuild = channel == 'ios-store' || channel == 'android-cn';
      await tester.pumpWidget(
        MaterialApp(
          home: OpenMuseLoginScreen(
            authentication: auth,
            mobileLayout: true,
            // Store runs must exercise the release default. Force the
            // deferred path in ordinary host test runs as well.
            deferMethodDiscovery: storeBuild ? null : true,
            termsUri: Uri.parse('https://legal.test/terms'),
            privacyUri: Uri.parse('https://legal.test/privacy'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(String key) async {
        final target = find.byKey(ValueKey(key));
        await tester.ensureVisible(target);
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      expect(provider.settingsCalls, 0);
      await tap('auth.provider-douyin');
      expect(provider.settingsCalls, 0);
      await tap('auth.agreement');
      expect(provider.settingsCalls, 1);
      await tap('auth.agreement');
      await tap('auth.provider-douyin');
      expect(provider.settingsCalls, 1);
      expect(sdk.calls, 0);
    },
  );

  testWidgets(
    'public discovery does not initialize native SDK before consent',
    (tester) async {
      final provider = NativeProvider(), sdk = Authorization();
      final auth = GoTrueAuthenticationController(
        provider: provider,
        store: MemoryAuthSessionStore(),
        douyinAuthorization: sdk,
        signInPolicy: const GoTrueSignInPolicy(
          methods: {OpenMuseSignInMethod.douyin},
        ),
      );
      addTearDown(auth.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: OpenMuseLoginScreen(
            authentication: auth,
            termsUri: Uri.parse('https://legal.test/terms'),
            privacyUri: Uri.parse('https://legal.test/privacy'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(provider.settingsCalls, 1);
      expect(sdk.calls, 0);
      expect(
        find.byKey(const ValueKey('auth.provider-douyin')),
        findsOneWidget,
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('auth.provider-douyin')),
      );
      await tester.tap(find.byKey(const ValueKey('auth.provider-douyin')));
      await tester.pumpAndSettle();
      expect(provider.settingsCalls, 1);
      expect(sdk.calls, 0);
      await tester.ensureVisible(find.byKey(const ValueKey('auth.agreement')));
      await tester.tap(find.byKey(const ValueKey('auth.agreement')));
      await tester.pumpAndSettle();
      expect(provider.settingsCalls, 1);
      expect(sdk.calls, 0);
      await tester.ensureVisible(
        find.byKey(const ValueKey('auth.provider-douyin')),
      );
      await tester.tap(find.byKey(const ValueKey('auth.provider-douyin')));
      await tester.pump();
      expect(sdk.calls, 1);
      auth.cancelAlternativeSignIn();
      sdk.waiting.complete('late-code');
      await tester.pumpAndSettle();
      expect(provider.exchanges, 0);
    },
  );
  test(
    'preview binding requests login and whitelist together; normal login omits whitelist',
    () async {
      final scopes = <String>[], states = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        final a = Map<String, Object?>.from(call.arguments as Map);
        scopes.add(a['scope']! as String);
        states.add(a['state']! as String);
        return {'state': a['state'], 'code': 'login-code'};
      });
      final auth = NativeDouyinAuthorization(channel: channel);
      expect(await auth.authorize(joinPreviewWhitelist: true), 'login-code');
      expect(scopes, ['user_info,trial.whitelist']);
      expect(await auth.authorize(), 'login-code');
      expect(scopes, ['user_info,trial.whitelist', 'user_info']);
      expect(states[0], isNot(states[1]));
    },
  );
  test(
    'preview permission callback without a login code is rejected',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        final a = Map<String, Object?>.from(call.arguments as Map);
        return {'state': a['state'], 'code': ''};
      });
      await expectLater(
        NativeDouyinAuthorization(
          channel: channel,
        ).authorize(joinPreviewWhitelist: true),
        throwsA(isA<AuthFailure>()),
      );
    },
  );
  test('wrong callback state never produces an authorization code', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => {'state': 'wrong', 'code': 'code'},
    );
    await expectLater(
      NativeDouyinAuthorization(channel: channel).authorize(),
      throwsA(isA<AuthFailure>()),
    );
  });
  test('native cancellation rejects a late callback', () async {
    final entered = Completer<void>(), reply = Completer<Object?>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'cancel') return null;
      entered.complete();
      return reply.future;
    });
    final auth = NativeDouyinAuthorization(channel: channel);
    final result = auth.authorize();
    final assertion = expectLater(result, throwsA(isA<AuthFailure>()));
    await entered.future;
    await auth.cancel();
    reply.complete({'state': 'old', 'code': 'old-code'});
    await assertion;
  });
  test(
    'Douyin uses native code exchange without opening OAuth browser',
    () async {
      final provider = NativeProvider(),
          sdk = Authorization(),
          store = MemoryAuthSessionStore();
      final controller = GoTrueAuthenticationController(
        provider: provider,
        store: store,
        douyinAuthorization: sdk,
        signInPolicy: const GoTrueSignInPolicy(
          methods: {OpenMuseSignInMethod.douyin},
        ),
      );
      addTearDown(controller.dispose);
      await controller.prepareSignInMethods();
      expect(controller.signInMethods, {OpenMuseSignInMethod.douyin});
      final login = controller.signInWithProvider(OpenMuseSignInMethod.douyin);
      sdk.waiting.complete('real-sdk-code');
      await login;
      expect(provider.exchanges, 1);
      expect(provider.code, 'real-sdk-code');
      expect((await store.read())?.user.oauthProvider, 'douyin');
      expect(controller.snapshot.identity?.displayName, 'Test nickname');
      expect(controller.snapshot.identity?.provider, 'douyin');
      final restored = GoTrueAuthenticationController(
        provider: provider,
        store: store,
      );
      addTearDown(restored.dispose);
      await restored.restore();
      expect(restored.snapshot.identity?.displayName, 'Test nickname');
      expect(restored.snapshot.identity?.provider, 'douyin');
    },
  );
  test(
    'canceled controller never exchanges a late native code or persists a session',
    () async {
      final provider = NativeProvider(),
          sdk = Authorization(),
          store = MemoryAuthSessionStore();
      final controller = GoTrueAuthenticationController(
        provider: provider,
        store: store,
        douyinAuthorization: sdk,
        signInPolicy: const GoTrueSignInPolicy(
          methods: {OpenMuseSignInMethod.douyin},
        ),
      );
      addTearDown(controller.dispose);
      await controller.prepareSignInMethods();
      final login = controller.signInWithProvider(OpenMuseSignInMethod.douyin);
      controller.cancelAlternativeSignIn();
      sdk.waiting.complete('late-code');
      await login;
      expect(provider.exchanges, 0);
      expect(await store.read(), isNull);
    },
  );
  test(
    'missing native adapter hides Douyin even when the server enables it',
    () async {
      final controller = GoTrueAuthenticationController(
        provider: NativeProvider(),
        store: MemoryAuthSessionStore(),
        signInPolicy: const GoTrueSignInPolicy(
          methods: {OpenMuseSignInMethod.douyin},
        ),
      );
      addTearDown(controller.dispose);
      await controller.prepareSignInMethods();
      expect(controller.signInMethods, isEmpty);
    },
  );
  test(
    'one-time code is POSTed only to the configured auth endpoint and returns GoTrue session',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final observed = Completer<void>();
      server.listen((r) async {
        expect(r.method, 'POST');
        expect(r.uri.path, '/gotrue/token');
        expect(r.uri.queryParameters, {'grant_type': 'douyin'});
        expect(jsonDecode(await utf8.decoder.bind(r).join()), {
          'code': 'sdk-code',
        });
        r.response.headers.contentType = ContentType.json;
        r.response.write(jsonEncode(session().toJson()));
        await r.response.close();
        observed.complete();
      });
      final client = GoTrueHttpClient(
        clientFactory: () => LoopbackHttpOverrides().createHttpClient(null),
        config: GoTrueClientConfig(
          origin: Uri.parse('http://127.0.0.1:${server.port}/gotrue'),
          allowInsecureLoopback: true,
        ),
      );
      expect(
        (await client.exchangeDouyinCode('sdk-code')).user.id,
        'douyin-user',
      );
      await observed.future;
    },
  );
}
