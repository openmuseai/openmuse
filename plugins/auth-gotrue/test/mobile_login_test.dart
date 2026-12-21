import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_auth_gotrue/openmuse_auth_gotrue.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';
import 'additional_auth_test.dart' as f;
import 'alternative_login_test.dart' show tap;

void main() {
  final release = InstalledRelease.parse(
    File(
      '../../packages/openmuse_runtime_config/assets/releases/ios-app-store.json',
    ).readAsStringSync(),
  );
  test('mobile release catalogs expose only the installed regional methods', () {
    final mobile =
        jsonDecode(
              File(
                '../../app/openmuse_mobile/assets/mobile_sign_in.json',
              ).readAsStringSync(),
            )
            as Map;
    for (final installed in [
      release,
      for (final market in ['china', 'overseas'])
        InstalledRelease.parse(
          File(
            '../../packages/openmuse_runtime_config/assets/releases/$market.json',
          ).readAsStringSync(),
        ),
    ]) {
      final regions = installed.regions.where((r) => r.available);
      expect(regions, isNotEmpty);
      for (final region in regions) {
        final cfg = region.bundle!.snapshot;
        final country = (cfg.json['scope'] as Map)['dataRegion'];
        expect(country, region.id);
        final providers = mobile[country == 'cn' ? 'cn' : 'overseas'] as List;
        expect(providers.toSet().length, providers.length);
        final permitted = GoTrueSignInPolicy.mobile(
          cfg,
          installed: providers
              .map((s) => OpenMuseSignInMethod.values.byName(s as String))
              .toSet(),
        );
        expect(
          permitted.methods.map((method) => method.name),
          unorderedEquals(providers),
        );
      }
    }
  });
  final all = OpenMuseSignInMethod.values.toSet();
  Finder key(String name) => find.byKey(ValueKey('auth.$name'));
  for (final region in release.regions.where((r) => r.available)) {
    final cn = region.id == 'cn';
    final policy = GoTrueSignInPolicy.mobile(
      region.bundle!.snapshot,
      installed: all,
    );
    test('mobile policy excludes foreign providers in ${region.id}', () {
      expect(
        policy.methods,
        cn
            ? {
                OpenMuseSignInMethod.wechat,
                OpenMuseSignInMethod.douyin,
                OpenMuseSignInMethod.phone,
              }
            : {OpenMuseSignInMethod.google, OpenMuseSignInMethod.apple},
      );
      expect(
        GoTrueSignInPolicy.mobile(
          region.bundle!.snapshot,
          installed: {},
        ).methods,
        isEmpty,
      );
    });
    for (final size in [const Size(390, 844), const Size(320, 568)]) {
      testWidgets('R1.4 ${region.id} $size', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final provider = f.Provider();
        final browser = f.Browser(),
            auth = f.controller(provider, browser: browser, policy: policy);
        addTearDown(auth.dispose);
        String? selected;
        await tester.pumpWidget(
          OpenMuseServiceCountryScope(
            region: region,
            regions: release.regions,
            canChange: true,
            onSelect: (id) async {
              selected = id;
            },
            child: MaterialApp(
              theme: ThemeData(
                brightness: size.width < 350
                    ? Brightness.dark
                    : Brightness.light,
              ),
              home: OpenMuseLoginScreen(
                authentication: auth,
                mobileLayout: true,
                onAnonymous: () {},
                termsUri: Uri.parse('https://example.test/terms'),
                privacyUri: Uri.parse('https://example.test/privacy'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final primary = cn ? 'provider-wechat' : 'provider-google';
        final secondary = cn ? 'provider-douyin' : 'provider-apple';
        expect(tester.getSize(key(primary)).height, 54);
        expect(tester.getSize(key(secondary)), tester.getSize(key(primary)));
        expect(
          tester.getTopLeft(key(secondary)).dy -
              tester.getBottomLeft(key(primary)).dy,
          12,
        );
        expect(key(secondary).hitTestable(), findsOneWidget);
        expect(key('provider-douyin'), cn ? findsOneWidget : findsNothing);
        expect(key('provider-wechat'), cn ? findsOneWidget : findsNothing);
        expect(key('provider-google'), cn ? findsNothing : findsOneWidget);
        await tap(tester, 'auth.$secondary');
        expect(browser.authorization, isNull);
        expect(key('agreement-error'), findsOneWidget);
        expect(key('start-phone'), cn ? findsOneWidget : findsNothing);
        expect(key('provider-apple'), cn ? findsNothing : findsOneWidget);
        await tap(tester, 'auth.' + primary);
        expect(browser.authorization, isNull);
        expect(key('agreement-error'), findsOneWidget);
        await tap(tester, 'auth.more');
        expect(key('choice-douyin'), findsNothing);
        expect(key('choice-apple'), findsNothing);
        await tester.tap(find.byIcon(Icons.close).last);
        await tester.pumpAndSettle();
        if (cn) {
          await tap(tester, 'auth.start-phone');
          await tester.enterText(key('phone-number'), '13800000000');
          await tester.pumpAndSettle();
          await tap(tester, 'auth.send-phone-code');
          expect(key('agreement-error'), findsOneWidget);
          await tap(tester, 'auth.back-welcome');
        }
        await tap(tester, 'auth.start-email');
        expect(key('email'), findsOneWidget);
        await tap(tester, 'auth.back-welcome');
        expect(provider.settingsCalls, 1);
        expect(provider.sends, 0);
        expect(provider.exchanges, 0);
        expect(browser.authorization, isNull);
        await tap(tester, 'auth.agreement');
        await tap(tester, 'auth.service-country');
        expect(find.textContaining('Language does not change'), findsNothing);
        expect(key('choice-us'), findsOneWidget);
        expect(key('choice-cn'), findsOneWidget);
        await tap(tester, 'auth.choice-' + (cn ? 'us' : 'cn'));
        expect(selected, cn ? 'us' : 'cn');
        expect(tester.widget<Checkbox>(key('agreement')).value, isFalse);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
