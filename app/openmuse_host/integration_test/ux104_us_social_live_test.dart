import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:openmuse_auth_gotrue/openmuse_auth_gotrue.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:path_provider/path_provider.dart';

import 'package:openmuse_host/main.dart' as app;
import 'package:openmuse_host/src/host/endpoint_config.dart';
import '../../../plugins/auth-gotrue/test/support/observed_oauth_platform.dart';
import '../../openmuse_mobile/integration_test/support/device_result.dart';

// Real application and OS OAuth browser. The human completes the provider's
// sign-in UI. The host input contains only a start/abort signal, never credentials.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  recordDeviceResult(binding);
  const selected = String.fromEnvironment('UX104_SOCIAL_PROVIDER');
  final providers = selected == 'both' ? ['google', 'apple'] : [selected];
  for (final provider in providers) {
    testWidgets(
      'Desktop live $provider options and sign-in',
      (tester) async {
        expect({'google', 'apple'}.contains(provider), isTrue);
        final release = await loadInstalledRelease();
        expect(release.id, 'ux104-overseas-social-qa');
        final config = release.regions.single.bundle!.snapshot;
        expect(
          config.serviceUri(ServiceId.auth).toString(),
          'https://us.openmuseai.com/gotrue',
        );
        final support = await getApplicationSupportDirectory();
        final status = File('${support.path}/ux104-social-status.json');
        final input = File('${support.path}/ux104-social-input.json');
        final milestones = <String>[];
        final diagnostics = <String, Object?>{};
        Future<void> stage(String phase) async {
          binding.reportData = {
            'provider': provider,
            'phase': phase,
            'milestones': List<String>.of(milestones),
            'realLoginVerified': milestones.contains('live-cloud-bootstrap'),
            'diagnostics': Map<String, Object?>.of(diagnostics),
          };
          final body = jsonEncode(binding.reportData);
          await status.writeAsString(body, flush: true);
          await File(
            '${support.path}/ux104-social-$provider-status.json',
          ).writeAsString(body, flush: true);
        }

        Future<void> tick() async {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 200)),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }

        Future<void> until(bool Function() ready, {int attempts = 300}) async {
          for (var i = 0; i < attempts && !ready(); i++) {
            await tick();
          }
          expect(
            ready(),
            isTrue,
            reason: 'Expected live OAuth state not reached.',
          );
        }

        Finder key(String value) => find.byKey(ValueKey(value));
        ButtonStyleButton providerButton() {
          final entry = key('auth.provider-$provider');
          final widget = tester.widget(entry);
          if (widget is ButtonStyleButton) return widget;
          return tester.widget<ButtonStyleButton>(
            find.descendant(
              of: entry,
              matching: find.byWidgetPredicate(
                (widget) => widget is ButtonStyleButton,
              ),
            ),
          );
        }

        GoTrueAuthenticationController? auth;
        final platformObserver = installObservedOAuthPlatform((value) async {
          diagnostics['oauthCallback'] = value;
          await stage('os-callback-received');
        });
        try {
          await stage('starting');
          await tester.runAsync(() async {
            // Only this QA bundle's isolated Keychain account is affected.
            // A prior interrupted run may have persisted a valid session.
            final store = SecureAuthSessionStore(
              values: FlutterSecureValueStore.macOsCompatible(
                accountName: HostEndpointConfig.fromEnvironment(
                  config: config,
                ).authKeychainAccount,
              ),
              key: config.authSessionStorageKey,
            );
            final previous = await store.read();
            if (previous != null) {
              try {
                await GoTrueHttpClient(
                  config: GoTrueClientConfig(
                    origin: config.serviceUri(ServiceId.auth),
                  ),
                ).logout(previous.accessToken);
                diagnostics['previousQaSessionRemoteLogout'] = true;
              } on Object {
                diagnostics['previousQaSessionRemoteLogout'] = false;
              }
              await store.delete();
              diagnostics['previousQaSessionCleared'] = true;
            }
          });
          await app.main();
          await until(
            () => find.byType(OpenMuseLoginScreen).evaluate().isNotEmpty,
          );
          await tester.pumpAndSettle();
          final login = tester.widget<OpenMuseLoginScreen>(
            find.byType(OpenMuseLoginScreen),
          );
          auth = login.authentication as GoTrueAuthenticationController;
          expect(auth.snapshot.isAuthenticated, isFalse);
          expect(key('legal-checkbox'), findsNothing);
          expect(key('auth.service-country'), findsNothing);
          final agreement = key('auth.agreement');
          Future<void> setAgreement(bool accepted) async {
            if (tester.widget<Checkbox>(agreement).value != accepted) {
              await tester.tap(agreement);
            }
            await tester.pumpAndSettle();
            expect(tester.widget<Checkbox>(agreement).value, accepted);
          }

          expect(tester.widget<Checkbox>(agreement).value, isFalse);
          expect(key('auth.provider-$provider'), findsOneWidget);
          expect(providerButton().onPressed, isNotNull);

          diagnostics['beforeConsent'] = {
            'providerVisible': true,
            'providerEnabled': true,
            'agreementChecked': false,
            'discoveredCount': auth.signInMethods.length,
          };
          milestones.add('configured-option-visible-normal-before-consent');
          await stage('options-visible-before-consent');
          final deadline = DateTime.now().add(const Duration(minutes: 10));
          var start = false;
          while (DateTime.now().isBefore(deadline) && !start) {
            if (await input.exists()) {
              final value = jsonDecode(await input.readAsString());
              await input.delete();
              expect(
                value is Map && value['abort'] != true,
                isTrue,
                reason: 'Live OAuth run aborted.',
              );
              start = value is Map && value['start'] == true;
            }
            if (!start) await tick();
          }
          expect(start, isTrue, reason: 'No operator start signal.');
          await setAgreement(true);
          diagnostics.addAll({
            'policyMethods': auth.signInPolicy.methods
                .map((v) => v.name)
                .toList(),
            'discoveredMethods': auth.signInMethods.map((v) => v.name).toList(),
            'discoveryFailed': auth.signInMethodsFailed,
            'agreementChecked': tester.widget<Checkbox>(agreement).value,
          });
          if (key('auth.provider-$provider').evaluate().isEmpty) {
            // runAsync reports uncaught errors to the test framework; capture
            // transport diagnostics inside it without recording response bodies.
            await tester.runAsync(() async {
              final client = HttpClient()
                ..connectionTimeout = const Duration(seconds: 8);
              try {
                auth!.networkGuard?.call();
                final origin = config.serviceUri(ServiceId.auth);
                diagnostics['networkOverride'] = HttpOverrides
                    .current
                    ?.runtimeType
                    .toString();
                try {
                  final addresses = await InternetAddress.lookup(
                    origin.host,
                  ).timeout(const Duration(seconds: 8));
                  diagnostics['dnsAddressCount'] = addresses.length;
                  diagnostics['dnsMatchesUsServer'] = addresses.any(
                    (v) => v.address == '3.15.16.48',
                  );
                } on SocketException catch (error) {
                  diagnostics['systemDnsErrorCode'] = error.osError?.errorCode;
                }
                final request = await client
                    .getUrl(origin.replace(path: '${origin.path}/settings'))
                    .timeout(const Duration(seconds: 8));
                request.followRedirects = false;
                final response = await request.close().timeout(
                  const Duration(seconds: 10),
                );
                diagnostics['directSettingsStatus'] = response.statusCode;
                if (response.statusCode == 200) {
                  final body = await utf8.decoder
                      .bind(response)
                      .join()
                      .timeout(const Duration(seconds: 10));
                  diagnostics['directSettingsProviders'] =
                      GoTrueSettings.fromJson(
                        (jsonDecode(body) as Map).cast<String, Object?>(),
                      ).providers.toList();
                }
              } on AuthFailure catch (error) {
                diagnostics['settingsFailureKind'] = error.kind.name;
              } on SocketException catch (error) {
                diagnostics['settingsFailureKind'] = 'socket';
                diagnostics['socketErrorCode'] = error.osError?.errorCode;
                diagnostics['socketErrorMessage'] = error.osError?.message;
              } on HandshakeException {
                diagnostics['settingsFailureKind'] = 'tls-handshake';
              } on Object catch (error) {
                diagnostics['settingsFailureKind'] = error.runtimeType
                    .toString();
              } finally {
                client.close(force: true);
              }
            });
            await stage('provider-discovery-failed');
          }
          expect(
            key('auth.provider-$provider'),
            findsOneWidget,
            reason: 'Live provider is unavailable; see redacted diagnostics.',
          );
          expect(providerButton().onPressed, isNotNull);
          await setAgreement(false);
          await tester.pumpAndSettle();
          expect(key('auth.provider-$provider'), findsOneWidget);
          expect(providerButton().onPressed, isNotNull);
          milestones.add(
            'configured-option-visible-normal-after-consent-revoked',
          );
          await setAgreement(true);
          expect(providerButton().onPressed, isNotNull);
          milestones.add('consent-and-live-provider-discovery');
          await stage('ready-for-$provider');

          await tester.tap(key('auth.provider-$provider'));
          await stage('awaiting-provider-authorization');
          // OS authorization can leave the desktop window without a drawable
          // frame. Observe the real controller independently of tester.pump;
          // the callback, HTTP exchange and secure storage remain real IO.
          await tester.runAsync(() async {
            final deadline = DateTime.now().add(const Duration(minutes: 6));
            while (DateTime.now().isBefore(deadline) &&
                !auth!.snapshot.isAuthenticated &&
                auth.snapshot.phase != OpenMuseAuthenticationPhase.failure &&
                auth.snapshot.phase != OpenMuseAuthenticationPhase.signedOut) {
              await Future<void>.delayed(const Duration(milliseconds: 200));
            }
          });
          diagnostics['authPhase'] = auth.snapshot.phase.name;
          diagnostics['authFailureCode'] = auth.snapshot.failureCode;
          await stage('provider-authorization-returned');
          expect(auth.snapshot.isAuthenticated, isTrue);
          milestones.add('native-pkce-code-exchange-and-app-bootstrap');

          final store = SecureAuthSessionStore(
            values: FlutterSecureValueStore.macOsCompatible(
              accountName: HostEndpointConfig.fromEnvironment(
                config: config,
              ).authKeychainAccount,
            ),
            key: config.authSessionStorageKey,
          );
          final saved = await tester.runAsync(store.read);
          expect(
            saved != null && saved.user.id == auth.snapshot.identity?.subject,
            isTrue,
          );
          expect(saved!.user.oauthProvider, provider);
          milestones.add('secure-session-persisted');
          final client = GoTrueHttpClient(
            config: GoTrueClientConfig(
              origin: config.serviceUri(ServiceId.auth),
            ),
          );
          final refreshed = await tester.runAsync(
            () => auth!.accessToken(forceRefresh: true),
          );
          expect(refreshed != null && refreshed.isNotEmpty, isTrue);
          final user = await tester.runAsync(
            () => client.currentUser(refreshed!),
          );
          expect(user?.id == saved.user.id, isTrue);
          milestones.add('live-token-refresh-and-user-validation');
          final persisted = await tester.runAsync(store.read);
          expect(persisted != null, isTrue);
          await tester.runAsync(
            () => AppFlowyAccountBootstrapper(
              cloudOrigin: config.serviceUri(ServiceId.cloud),
            ).bootstrap(persisted!),
          );
          milestones.add('live-cloud-bootstrap');
          await stage('verified-sign-in');

          await tester.runAsync(auth.signOut);
          expect(auth.snapshot.isAuthenticated, isFalse);
          expect(await tester.runAsync(store.read), isNull);
          milestones.add('local-sign-out-clears-secure-session');
          await stage('completed');
        } finally {
          if (auth != null &&
              !milestones.contains('local-sign-out-clears-secure-session')) {
            await tester.runAsync(auth.signOut);
          }
          platformObserver();
          await stage(
            milestones.contains('local-sign-out-clears-secure-session')
                ? 'completed'
                : 'failed-or-incomplete',
          );
        }
      },
      timeout: const Timeout(Duration(minutes: 16)),
    );
  }
}
