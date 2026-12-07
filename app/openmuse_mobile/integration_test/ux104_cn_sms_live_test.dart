import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:openmuse_auth_gotrue/openmuse_auth_gotrue.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';
import 'package:path_provider/path_provider.dart';

import 'package:openmuse_mobile/main.dart' as app;

// Real app, domestic GoTrue, user-received OTP, and Cloud bootstrap. The host
// supplies input in this QA package's private data directory, never in a Dart
// define, screenshot, report, or source file. There is no production test hook.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Domestic live phone registration and subsequent sign-in',
    (tester) async {
      final release = await loadInstalledRelease();
      expect(release.id, 'ux104-china-sms-qa');
      expect(release.market, 'china');
      final support = await getApplicationSupportDirectory();
      final input = File('${support.path}/ux104-sms-input.json');
      final status = File('${support.path}/ux104-sms-status.json');
      final milestones = <String>[];
      DateTime? lastCodeRequest;

      Future<void> stage(String phase) async {
        await status.writeAsString(
          jsonEncode({'phase': phase, 'milestones': milestones}),
          flush: true,
        );
      }

      Future<void> tick() async {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }

      Future<void> until(bool Function() condition) async {
        for (var i = 0; i < 300 && !condition(); i++) {
          await tick();
        }
        expect(
          condition(),
          isTrue,
          reason: 'Expected live UI state not reached.',
        );
      }

      Future<Map<String, dynamic>> takeInput() async {
        final deadline = DateTime.now().add(const Duration(minutes: 4));
        while (DateTime.now().isBefore(deadline)) {
          if (await input.exists()) {
            final value = jsonDecode(await input.readAsString());
            await input.delete();
            if (value is Map<String, dynamic> && value['abort'] != true) {
              return value;
            }
            await stage('delivery-not-confirmed');
            fail('SMS delivery not confirmed; live login remains unverified.');
          }
          await tick();
        }
        await stage('input-expired');
        fail('No current user-received code; live login remains unverified.');
      }

      Finder key(String name) => find.byKey(ValueKey(name));
      await app.main();
      final legal = key('legal-checkbox');
      final myTab = key('wb-tab-我的');
      await until(
        () => legal.evaluate().isNotEmpty || myTab.evaluate().isNotEmpty,
      );
      if (legal.evaluate().isNotEmpty) {
        expect(tester.widget<CheckboxListTile>(legal).value, isFalse);
        await tester.tap(legal);
        await tester.pump();
        await tester.tap(key('legal-accept'));
      }
      await until(() => myTab.evaluate().isNotEmpty);

      Future<OpenMuseAuthenticationController> openLogin() async {
        await tester.tap(myTab);
        await until(() => key('my-account').evaluate().isNotEmpty);
        await tester.tap(key('my-account'));
        await until(
          () => find.byType(OpenMuseLoginScreen).evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();
        final authentication = tester
            .widget<OpenMuseLoginScreen>(find.byType(OpenMuseLoginScreen))
            .authentication;
        expect(authentication.snapshot.isAuthenticated, isFalse);
        final agreement = key('auth.agreement');
        expect(tester.widget<Checkbox>(agreement).value, isFalse);
        expect(key('auth.start-phone'), findsNothing);
        await tester.tap(agreement);
        await until(() => key('auth.start-phone').evaluate().isNotEmpty);
        milestones.add('consent-and-live-phone-discovery');
        await tester.tap(key('auth.start-phone'));
        await until(() => key('auth.phone-number').evaluate().isNotEmpty);
        return authentication;
      }

      try {
        final authentication = await openLogin();
        await stage('awaiting-number');
        final number = (await takeInput())['phone'];
        expect(
          number is String && RegExp(r'^1[3-9]\d{9}$').hasMatch(number),
          isTrue,
        );

        Future<void> submitCode(
          OpenMuseAuthenticationController auth,
          String label,
        ) async {
          final previousRequest = lastCodeRequest;
          if (previousRequest != null) {
            await stage('$label-waiting-resend-window');
            while (DateTime.now().difference(previousRequest) <
                const Duration(seconds: 61)) {
              await tick();
            }
          }
          await tester.enterText(key('auth.phone-number'), number as String);
          await tester.tap(key('auth.send-phone'));
          await until(
            () =>
                auth.snapshot.phase ==
                    OpenMuseAuthenticationPhase.awaitingPasscode ||
                auth.snapshot.phase == OpenMuseAuthenticationPhase.failure,
          );
          if (auth.snapshot.phase == OpenMuseAuthenticationPhase.failure) {
            await stage('$label-send-failed');
            fail('Domestic live OTP request failed.');
          }
          milestones.add('$label-code-request-accepted');
          lastCodeRequest = DateTime.now();
          await stage('$label-awaiting-code');
          final code = (await takeInput())['code'];
          expect(code is String && RegExp(r'^\d{6}$').hasMatch(code), isTrue);
          await tester.enterText(key('auth.phone-code'), code as String);
          await tester.tap(key('auth.verify-phone'));
          await until(
            () =>
                auth.snapshot.isAuthenticated ||
                auth.snapshot.phase == OpenMuseAuthenticationPhase.failure,
          );
          if (!auth.snapshot.isAuthenticated) {
            await stage('$label-verification-failed');
            fail('Real OTP verification or Cloud bootstrap failed.');
          }
          milestones.add('$label-session-and-cloud-bootstrap');
        }

        await submitCode(authentication, 'registration');
        final token = await authentication.accessToken(forceRefresh: true);
        expect(token?.isNotEmpty, isTrue, reason: 'Real refresh must succeed.');
        milestones.add('real-session-refresh');
        await authentication.signOut();
        expect(authentication.snapshot.isAuthenticated, isFalse);
        milestones.add('real-sign-out');
        // Existing account signs in again through the same public UI.
        final again = await openLogin();
        await submitCode(again, 'sign-in');
        await stage('verified');
        binding.reportData = {
          'milestones': milestones,
          'realLoginVerified': true,
        };
      } finally {
        if (await input.exists()) await input.delete();
        binding.reportData ??= {
          'milestones': milestones,
          'realLoginVerified': false,
        };
      }
    },
    timeout: const Timeout(Duration(minutes: 15)),
  );
}
