import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';
import 'package:openmuse_auth_gotrue/openmuse_auth_gotrue.dart';
import 'additional_auth_test.dart' as f;

Future<void> tap(WidgetTester tester, String key) async {
  final finder = find.byKey(ValueKey(key));
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

ButtonStyleButton button(WidgetTester tester, String key) {
  final entry = find.byKey(ValueKey(key));
  final widget = tester.widget(entry);
  if (widget is ButtonStyleButton) return widget;
  return tester.widget<ButtonStyleButton>(
    find.descendant(
      of: entry,
      matching: find.byWidgetPredicate((widget) => widget is ButtonStyleButton),
    ),
  );
}

void main() {
  Future<void> mount(
    WidgetTester tester,
    GoTrueAuthenticationController auth, {
    double textScale = 1,
    String revision = '1',
    ValueChanged<Uri>? onOpenLegalUri,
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
          onOpenLegalUri: onOpenLegalUri,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'unchecked consent performs public discovery loads once while unchecked consent blocks OAuth and SMS',
    (tester) async {
      final p = f.Provider(), b = f.Browser();
      final c = f.controller(p, browser: b);
      addTearDown(c.dispose);
      await mount(tester, c);
      await tester.pumpAndSettle();
      expect(p.settingsCalls, 1);
      expect(
        find.byKey(const ValueKey('auth.provider-google')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('auth.provider-apple')), findsOneWidget);
      expect(button(tester, 'auth.provider-google').onPressed, isNotNull);
      expect(button(tester, 'auth.provider-apple').onPressed, isNotNull);
      await tap(tester, 'auth.provider-google');
      await tap(tester, 'auth.provider-apple');
      expect(find.byKey(const ValueKey('auth.start-phone')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('auth.provider-wechat')),
        findsOneWidget,
      );
      expect(button(tester, 'auth.start-phone').onPressed, isNotNull);
      expect(button(tester, 'auth.provider-wechat').onPressed, isNotNull);
      await tap(tester, 'auth.start-phone');
      await tap(tester, 'auth.provider-wechat');
      await tap(tester, 'auth.start-email');
      await tap(tester, 'auth.start-sign-up');
      expect(find.byKey(const ValueKey('auth.signup-email')), findsNothing);
      expect(
        find.byKey(const ValueKey('auth.agreement-error')),
        findsOneWidget,
      );
      expect(p.settingsCalls, 1);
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
      expect(c.signInMethods, isNotEmpty);
      expect(
        find.byKey(const ValueKey('auth.provider-google')),
        findsOneWidget,
      );
      expect(button(tester, 'auth.provider-google').onPressed, isNotNull);
      expect(p.settingsCalls, 2);
    },
  );
  testWidgets(
    'login has no country selector even in a changeable service scope',
    (tester) async {
      final auth = f.controller(f.Provider());
      addTearDown(auth.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: OpenMuseServiceCountryScope(
            region: const InstalledRegion('us', {'en': 'United States'}, null),
            regions: const [],
            canChange: true,
            onSelect: (_) async {},
            child: OpenMuseLoginScreen(authentication: auth),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('auth.service-country')), findsNothing);
      expect(find.text('United States'), findsNothing);
      expect(
        tester
            .widget<Checkbox>(find.byKey(const ValueKey('auth.agreement')))
            .value,
        isFalse,
      );
    },
  );
  testWidgets('legal links open without granting consent or requesting auth', (
    tester,
  ) async {
    final provider = f.Provider(), browser = f.Browser();
    final auth = f.controller(provider, browser: browser);
    addTearDown(auth.dispose);
    final opened = <Uri>[];
    await mount(tester, auth, onOpenLegalUri: opened.add);
    expect(find.byKey(const ValueKey('auth.provider-google')), findsOneWidget);
    await tap(tester, 'auth.terms');
    await tap(tester, 'auth.privacy');
    expect(opened.map((uri) => uri.path), ['/terms/1', '/privacy']);
    expect(
      tester
          .widget<Checkbox>(find.byKey(const ValueKey('auth.agreement')))
          .value,
      isFalse,
    );
    expect(find.byKey(const ValueKey('auth.provider-google')), findsOneWidget);
    expect(button(tester, 'auth.provider-google').onPressed, isNotNull);
    expect(provider.settingsCalls, 1);
    expect(provider.exchanges, 0);
    expect(browser.authorization, isNull);
  });
  testWidgets(
    'configured options remain visible while live discovery is pending',
    (tester) async {
      final pending = Completer<GoTrueSettings>();
      final provider = f.Provider()..metadata = pending.future;
      final auth = f.controller(provider);
      addTearDown(auth.dispose);
      await mount(tester, auth);
      await tap(tester, 'auth.agreement');
      expect(provider.settingsCalls, 1);
      expect(
        find.byKey(const ValueKey('auth.provider-google')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('auth.provider-apple')), findsOneWidget);
      expect(button(tester, 'auth.provider-google').onPressed, isNotNull);
      expect(button(tester, 'auth.start-phone').onPressed, isNotNull);
      expect(provider.sends, 0);
      pending.complete(
        const GoTrueSettings(emailEnabled: true, providers: {'google'}),
      );
      await tester.pumpAndSettle();
      expect(button(tester, 'auth.provider-google').onPressed, isNotNull);
      expect(find.byKey(const ValueKey('auth.provider-apple')), findsOneWidget);
      expect(find.byKey(const ValueKey('auth.start-phone')), findsOneWidget);
      expect(provider.exchanges, 0);
    },
  );
  testWidgets(
    'failed initial discovery shows a transient notice without changing rows',
    (tester) async {
      final pending = Completer<GoTrueSettings>();
      final provider = f.Provider()..metadata = pending.future;
      final auth = f.controller(provider);
      addTearDown(auth.dispose);
      await mount(tester, auth);
      pending.completeError(StateError('fixture unavailable'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('auth.provider-google')),
        findsOneWidget,
      );
      expect(button(tester, 'auth.provider-google').onPressed, isNotNull);
      expect(button(tester, 'auth.start-email').onPressed, isNotNull);
      expect(provider.settingsCalls, 1);
      expect(find.byKey(const ValueKey('auth.methods-error')), findsNothing);
      expect(
        find.byKey(const ValueKey('auth.connection-toast')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('auth.retry-methods')), findsNothing);
      await tap(tester, 'auth.agreement');
      expect(provider.settingsCalls, 1);
      expect(button(tester, 'auth.provider-google').onPressed, isNotNull);
      expect(provider.exchanges, 0);
    },
  );
  testWidgets('disabled policy does not show unconfigured providers', (
    tester,
  ) async {
    final provider = f.Provider();
    final auth = f.controller(provider, policy: const GoTrueSignInPolicy());
    addTearDown(auth.dispose);
    await mount(tester, auth);
    expect(find.byKey(const ValueKey('auth.provider-google')), findsNothing);
    expect(find.byKey(const ValueKey('auth.provider-apple')), findsNothing);
    expect(provider.settingsCalls, 0);
  });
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
    expect(c.signInMethods, isNotEmpty);
    expect(find.byKey(const ValueKey('auth.provider-google')), findsOneWidget);
    expect(button(tester, 'auth.provider-google').onPressed, isNotNull);
    expect(tester.takeException(), isNull);
  });
  testWidgets('login rows keep one normal style before and after consent', (
    tester,
  ) async {
    final auth = f.controller(f.Provider());
    addTearDown(auth.dispose);
    await mount(tester, auth);
    const keys = [
      'auth.provider-google',
      'auth.provider-apple',
      'auth.start-email',
      'auth.start-sign-up',
    ];
    final first = button(tester, keys.first);
    for (final key in keys) {
      final row = button(tester, key);
      expect(
        row.style!.foregroundColor!.resolve({}),
        first.style!.foregroundColor!.resolve({}),
      );
      expect(
        row.style!.backgroundColor!.resolve({}),
        first.style!.backgroundColor!.resolve({}),
      );
    }
    final initialColor = first.style!.foregroundColor!.resolve({});
    await tap(tester, 'auth.agreement');
    expect(
      button(tester, keys.first).style!.foregroundColor!.resolve({}),
      initialColor,
    );
  });

  testWidgets('email sign in and sign up share one row with one mail icon', (
    tester,
  ) async {
    final auth = f.controller(f.Provider());
    addTearDown(auth.dispose);
    await mount(tester, auth, textScale: 2);
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(320, 844);
    await tester.pumpAndSettle();
    final signIn = find.byKey(const ValueKey('auth.start-email'));
    final signUp = find.byKey(const ValueKey('auth.start-sign-up'));
    await tester.ensureVisible(signIn);
    final left = tester.getRect(signIn), right = tester.getRect(signUp);
    expect(left.center.dy, closeTo(right.center.dy, 0.1));
    expect(left.right, lessThanOrEqualTo(right.left));
    expect(left.height, greaterThanOrEqualTo(48));
    expect(right.height, greaterThanOrEqualTo(48));
    for (final entry in [signIn, signUp]) {
      final text = find.descendant(of: entry, matching: find.byType(Text));
      expect(
        tester.getRect(text).bottom,
        lessThanOrEqualTo(tester.getRect(entry).bottom),
      );
    }
    expect(
      find.descendant(of: signIn, matching: find.byIcon(Icons.mail_outline)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: signUp, matching: find.byType(Icon)),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('email registration opens directly and returns to welcome', (
    tester,
  ) async {
    final provider = f.Provider();
    final auth = f.controller(provider);
    addTearDown(auth.dispose);
    await mount(tester, auth);
    await tap(tester, 'auth.agreement');
    await tap(tester, 'auth.start-sign-up');
    expect(find.byKey(const ValueKey('auth.signup-email')), findsOneWidget);
    expect(find.byKey(const ValueKey('auth.email')), findsNothing);
    expect(provider.exchanges, 0);
    final back = find.byKey(const ValueKey('auth.back'));
    await tester.ensureVisible(back);
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('auth.start-sign-up')), findsOneWidget);
    await tap(tester, 'auth.start-email');
    expect(find.byKey(const ValueKey('auth.email')), findsOneWidget);
  });

  testWidgets('agreements use underlined keyboard focusable links', (
    tester,
  ) async {
    final auth = f.controller(f.Provider());
    addTearDown(auth.dispose);
    final opened = <Uri>[];
    await mount(tester, auth, onOpenLegalUri: opened.add);
    for (final key in ['auth.terms', 'auth.privacy']) {
      final link = tester.widget<TextButton>(find.byKey(ValueKey(key)));
      expect(link.onPressed, isNotNull);
      final text = tester.widget<Text>(
        find.descendant(
          of: find.byKey(ValueKey(key)),
          matching: find.byType(Text),
        ),
      );
      expect(text.style!.decoration, TextDecoration.underline);
      await tap(tester, key);
    }
    expect(opened.length, 2);
    expect(
      tester
          .widget<Checkbox>(find.byKey(const ValueKey('auth.agreement')))
          .value,
      isFalse,
    );
  });
}
