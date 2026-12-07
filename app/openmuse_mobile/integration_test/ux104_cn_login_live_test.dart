import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';

import 'package:openmuse_mobile/main.dart' as app;
import 'support/device_result.dart';

// Runs the real application, installed China bundle, config transport, and
// authentication adapters. This smoke test never submits an OTP or identity.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  recordDeviceResult(binding);

  testWidgets(
    'China live startup enforces consent and hides disabled providers',
    (tester) async {
      final release = await loadInstalledRelease();
      expect(
        release.market,
        'china',
        reason: 'Use the compiled China release.',
      );
      await app.main();

      Future<void> until(Finder finder) async {
        for (
          var attempt = 0;
          attempt < 600 && finder.evaluate().isEmpty;
          attempt++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 150)),
          );
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(finder, findsOneWidget);
      }

      final legal = find.byKey(const ValueKey('legal-checkbox'));
      final agreement = find.byKey(const ValueKey('auth.agreement'));
      final myTab = find.byKey(const ValueKey('wb-tab-我的'));
      // A fresh installation has a separate first-use consent gate.
      for (
        var attempt = 0;
        attempt < 600 && legal.evaluate().isEmpty && myTab.evaluate().isEmpty;
        attempt++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 150)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      if (legal.evaluate().isNotEmpty) {
        expect(tester.widget<CheckboxListTile>(legal).value, isFalse);
        await tester.tap(legal);
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('legal-accept')));
      }
      await until(myTab);
      await tester.tap(myTab);
      final account = find.byKey(const ValueKey('my-account'));
      await until(account);
      await tester.tap(account);
      await until(agreement);
      await tester.pumpAndSettle();
      expect(tester.widget<Checkbox>(agreement).value, isFalse);
      expect(find.byKey(const ValueKey('auth.provider-wechat')), findsNothing);
      expect(find.byKey(const ValueKey('auth.start-phone')), findsNothing);

      if (defaultTargetPlatform == TargetPlatform.android) {
        await binding.convertFlutterSurfaceToImage();
        await tester.pump();
      }
      Future<void> capture(String name) async {
        await binding.takeScreenshot(name);
      }

      await capture('ux104-cn-login-unchecked');

      await tester.tap(agreement);
      await tester.pump();
      // Give the real discovery request time to complete. These channels are
      // currently disabled by both installed policy and domestic /settings.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(seconds: 3)),
      );
      await tester.pump();
      expect(tester.widget<Checkbox>(agreement).value, isTrue);
      expect(find.byKey(const ValueKey('auth.provider-wechat')), findsNothing);
      expect(find.byKey(const ValueKey('auth.start-phone')), findsNothing);
      expect(find.byKey(const ValueKey('auth.start-email')), findsOneWidget);
      binding.reportData = {
        ...?binding.reportData,
        'milestones': [
          'china-production-startup',
          'consent-default-unchecked',
          'disabled-live-providers-hidden',
        ],
        'realLoginVerified': false,
      };
      await capture('ux104-cn-login-disabled-providers');
    },
  );
}
