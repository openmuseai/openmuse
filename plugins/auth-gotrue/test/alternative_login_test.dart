import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_auth_gotrue/openmuse_auth_gotrue.dart';
import 'additional_auth_test.dart' as f;

Future<void> tap(WidgetTester tester, String key) async {
  final finder = find.byKey(ValueKey(key));
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  Future<void> mount(
    WidgetTester tester,
    GoTrueAuthenticationController auth, {
    double textScale = 1,
    String revision = '1',
    Brightness brightness = Brightness.light,
  }) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: brightness),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: OpenMuseLoginScreen(
          authentication: auth,
          termsUri: Uri.parse('https://legal.test/terms/$revision'),
          privacyUri: Uri.parse('https://legal.test/privacy'),
        ),
      ),
    );
  }

  testWidgets(
    'unchecked consent performs zero capability, OAuth and SMS requests',
    (tester) async {
      final p = f.Provider(), b = f.Browser();
      final c = f.controller(p, browser: b);
      addTearDown(c.dispose);
      await mount(tester, c);
      await tester.pumpAndSettle();
      expect(p.settingsCalls, 0);
      expect(find.byKey(const ValueKey('auth.start-phone')), findsNothing);
      await tap(tester, 'auth.start-email');
      expect(p.settingsCalls, 0);
      expect(b.authorization, isNull);
      expect(p.sends, 0);
      await tap(tester, 'auth.agreement');
      expect(p.settingsCalls, 1);
      expect(
        find.byKey(const ValueKey('auth.provider-wechat')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('auth.provider-google')),
        findsOneWidget,
      );
      await tap(tester, 'auth.agreement');
      expect(c.signInMethods, isEmpty);
      expect(find.byKey(const ValueKey('auth.provider-google')), findsNothing);
    },
  );
  testWidgets(
    'provider cancellation unlocks email and discards late callback',
    (tester) async {
      final p = f.Provider(), b = f.Browser()..hold = true;
      final c = f.controller(p, browser: b);
      addTearDown(c.dispose);
      await mount(tester, c);
      await tap(tester, 'auth.agreement');
      await tap(tester, 'auth.provider-google');
      expect(
        find.byKey(const ValueKey('auth.cancel-provider')),
        findsOneWidget,
      );
      await tap(tester, 'auth.cancel-provider');
      b.waiting!.complete(
        Uri.parse('openmuse-auth://callback/complete?code=late'),
      );
      await tester.pumpAndSettle();
      expect(p.exchanges, 0);
      expect(c.snapshot.isAuthenticated, false);
      await tap(tester, 'auth.start-email');
      expect(find.byKey(const ValueKey('auth.email')), findsOneWidget);
    },
  );
  testWidgets(
    'phone UI sends only after a valid number, supports cooldown and change number',
    (tester) async {
      final p = f.Provider();
      final c = f.controller(p);
      addTearDown(c.dispose);
      await mount(tester, c);
      await tap(tester, 'auth.agreement');
      await tap(tester, 'auth.start-phone');
      expect(find.text('+86'), findsOneWidget);
      await tap(tester, 'auth.send-phone');
      expect(p.sends, 0);
      await tester.enterText(
        find.byKey(const ValueKey('auth.phone-number')),
        '13812345678',
      );
      await tap(tester, 'auth.send-phone');
      expect(p.sends, 1);
      expect(find.byKey(const ValueKey('auth.phone-code')), findsOneWidget);
      await tap(tester, 'auth.resend-phone');
      expect(p.sends, 1);
      await tester.enterText(
        find.byKey(const ValueKey('auth.phone-code')),
        '12345',
      );
      await tap(tester, 'auth.verify-phone');
      expect(p.verifies, 0);
      await tap(tester, 'auth.change-phone');
      expect(find.byKey(const ValueKey('auth.phone-number')), findsOneWidget);
      expect(find.byKey(const ValueKey('auth.phone-code')), findsNothing);
      await tap(tester, 'auth.send-phone');
      expect(p.sends, 1);
      await tap(tester, 'auth.phone-back');
      expect(find.byKey(const ValueKey('auth.start-email')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox()); // Disposes timer.
    },
  );
  for (final brightness in Brightness.values) {
    testWidgets('social and phone buttons fit large text in $brightness', (
      tester,
    ) async {
      final p = f.Provider();
      final c = f.controller(p);
      addTearDown(c.dispose);
      await mount(tester, c, textScale: 2, brightness: brightness);
      await tap(tester, 'auth.agreement');
      await tap(tester, 'auth.start-phone');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
  testWidgets('changed terms revoke a real controller discovery and consent', (
    tester,
  ) async {
    final p = f.Provider();
    final c = f.controller(p);
    addTearDown(c.dispose);
    await mount(tester, c);
    await tap(tester, 'auth.agreement');
    expect(c.signInMethods, isNotEmpty);
    await mount(tester, c, revision: '2');
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<Checkbox>(find.byKey(const ValueKey('auth.agreement')))
          .value,
      false,
    );
    expect(c.signInMethods, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
