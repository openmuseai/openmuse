import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_auth_gotrue/openmuse_auth_gotrue.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'additional_auth_test.dart' as f;

void main() {
  Future<void> mount(
    WidgetTester t,
    GoTrueAuthenticationController auth,
  ) async {
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(
      MaterialApp(home: OpenMuseLoginScreen(authentication: auth)),
    );
    await t.pumpAndSettle();
  }

  Finder key(String v) => find.byKey(ValueKey(v));

  testWidgets(
    'discovery is silent and does not gate an agreed configured login',
    (t) async {
      final pending = Completer<GoTrueSettings>();
      final provider = f.Provider()..metadata = pending.future;
      final browser = f.Browser()..hold = true;
      final auth = f.controller(provider, browser: browser);
      addTearDown(auth.dispose);
      await mount(t, auth);
      final before = t.getRect(key('auth.provider-google'));
      expect(find.textContaining('Loading sign-in'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await t.tap(key('auth.provider-google'));
      await t.pumpAndSettle();
      expect(browser.authorization, isNull);
      await t.tap(key('auth.agreement'));
      await t.pumpAndSettle();
      expect(t.getRect(key('auth.provider-google')), before);
      await t.tap(key('auth.provider-google'));
      await t.pump();
      expect(browser.authorization, isNotNull);
      expect(provider.exchanges, 0);
      // A delayed discovery result cannot cancel the user-initiated OAuth flow.
      pending.complete(const GoTrueSettings(emailEnabled: true, providers: {}));
      await t.pump();
      expect(auth.snapshot.phase, OpenMuseAuthenticationPhase.submitting);
      auth.cancelAlternativeSignIn();
      await t.pumpAndSettle();
    },
  );

  testWidgets(
    'phone entry and code request do not wait for advisory discovery',
    (t) async {
      final pending = Completer<GoTrueSettings>();
      final provider = f.Provider()..metadata = pending.future;
      final auth = f.controller(provider);
      addTearDown(auth.dispose);
      await mount(t, auth);
      await t.tap(key('auth.agreement'));
      await t.pumpAndSettle();
      await t.tap(key('auth.start-phone'));
      await t.pumpAndSettle();
      expect(key('auth.phone-number'), findsOneWidget);
      expect(provider.sends, 0);
      await t.enterText(key('auth.phone-number'), '13812345678');
      await t.tap(key('auth.send-phone'));
      await t.pumpAndSettle();
      expect(provider.sends, 1);
      expect(key('auth.phone-code'), findsOneWidget);
      pending.complete(const GoTrueSettings(emailEnabled: true, providers: {}));
      await t.pumpAndSettle();
    },
  );

  for (final entry in <String, Object>{
    'network': const AuthFailure(
      AuthFailureKind.network,
      'internal network detail',
    ),
    'service': const AuthFailure(
      AuthFailureKind.server,
      'internal server detail',
    ),
    'other': StateError('internal unexpected detail'),
  }.entries) {
    testWidgets(
      '${entry.key} discovery failure shows a friendly transient notice without layout movement',
      (t) async {
        final pending = Completer<GoTrueSettings>();
        final provider = f.Provider()..metadata = pending.future;
        final auth = f.controller(provider);
        addTearDown(auth.dispose);
        await mount(t, auth);
        final before = t.getRect(key('auth.provider-google'));
        pending.completeError(entry.value);
        await t.pumpAndSettle();
        expect(t.getRect(key('auth.provider-google')), before);
        expect(key('auth.connection-toast'), findsOneWidget);
        expect(key('auth.methods-error'), findsNothing);
        expect(key('auth.retry-methods'), findsNothing);
        expect(find.textContaining('internal'), findsNothing);
        expect(find.textContaining('Could not load'), findsNothing);
        final toast = t.widget<SnackBar>(key('auth.connection-toast'));
        expect(toast.action, isNull);
        expect(toast.behavior, SnackBarBehavior.floating);
        expect(auth.signInMethodsFailure?.name, entry.key);
        await t.pump(const Duration(seconds: 5));
        await t.pumpAndSettle();
        expect(key('auth.connection-toast'), findsNothing);
        expect(t.getRect(key('auth.provider-google')), before);
      },
    );
  }
}
