import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openmuse_i18n/openmuse_i18n.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_mobile/task_conversation_gate.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';

void main() {
  test(
    'offline defaults are scoped, without grants for audience-only rules',
    () {
      final cn = localDelivery('cn-production')!;
      final us = localDelivery('us-production')!;
      expect(cn['sequence'], 12);
      expect(us['sequence'], 3);
      expect(cn['value'], false);
      expect(us['value'], true);
      expect((cn['configurations'] as List).single['configId'], 10402);
      expect((us['configurations'] as List).single['configId'], 10401);
      expect(localDelivery(null), isNull);
      for (final s in ['cn-test', 'us-gray', 'us-test', 'cn-gray']) {
        if (developerConfigBuild) {
          expect(localDelivery(s)!['configurations'], isEmpty);
          expect(localDelivery(s)!['value'], false);
        } else {
          expect(localDelivery(s), isNull);
        }
      }
    },
  );
  test('China requires a valid decision and US keeps existing behavior', () {
    expect(taskAvailable(null, global: true, targeted: true), isFalse);
    expect(taskAvailable('cn-production', global: true), isFalse);
    expect(taskAvailable('cn-production', targeted: true), isTrue);
    expect(taskAvailable('cn-production', targeted: false), isFalse);
    expect(
      taskAvailable('cn-production', global: false, targeted: true),
      isFalse,
    );
    expect(
      taskDecisionKeys['cn-production']!.$2,
      isNot(taskDecisionKeys['us-production']!.$2),
    );
    expect(taskAvailable('cn-test'), isFalse);
    expect(taskAvailable('cn-gray', targeted: true), isTrue);
    expect(taskAvailable('us-production'), isTrue);
    expect(taskAvailable('us-production', targeted: false), isFalse);
    expect(
      taskAvailable('us-production', global: false, targeted: true),
      isFalse,
    );
    expect(distributionName('android-cn', false), '国内通用');
    expect(distributionName('android-play', false), 'Google Play');
    expect(distributionName('huawei', false), '华为应用市场');
    expect(distributionName('', true), 'App Store');
  });
  test('1.0.4 regional bundles select the correct policy', () {
    for (final name in ['china', 'ios-app-store', 'overseas']) {
      final release = jsonDecode(
        File(
          '../../packages/openmuse_runtime_config/assets/releases/$name.json',
        ).readAsStringSync(),
      );
      for (final region in release['regions']) {
        if (region['available'] != true) {
          expect(region['bundle'], isNull);
          continue;
        }
        final config = RuntimeConfig.fromJson(region['bundle']['snapshot']);
        expect(
          taskScope(config),
          region['id'] == 'cn' ? 'cn-production' : 'us-production',
        );
      }
    }
  });
  final file = Platform.environment['OPENMUSE_TEST_DECISIONS'];
  if (file != null) {
    final batch = jsonDecode(File(file).readAsStringSync());
    final verifier = SignedConfigVerifier(
      publicKeys: {batch['kid']: decodeConfigBase64(batch['publicKey'])},
    );
    if (Platform.environment['OPENMUSE_TEST_LOCAL_SERVER'] == '1') {
      for (final user in [
        'a41b2401-63c2-4b21-8b11-000000001001',
        'a41b2401-63c2-4b21-8b11-000000001009',
      ]) {
        test(
          '1.0.4 authenticated fetch against loopback targeting for $user',
          () async {
            PackageInfo.setMockInitialValues(
              appName: 'OpenMuse',
              packageName: 'test',
              version: '1.0.4',
              buildNumber: '1',
              buildSignature: '',
            );
            final release = jsonDecode(
              File(
                '../../packages/openmuse_runtime_config/assets/releases/overseas.json',
              ).readAsStringSync(),
            );
            final bundle = release['regions'][0]['bundle'];
            bundle['snapshot']['environment'] = 'gray';
            bundle['bootstrap']['publicKeys'] = {
              batch['kid']: batch['publicKey'],
            };
            final client = http.Client();
            addTearDown(client.close);
            final locale = OpenMuseLocaleController();
            final rt = OpenMuseClientRuntime(
              bundle: DeploymentBundle.parse(jsonEncode(bundle)),
              transport: HttpConfigTransport(client: client),
              store: MemoryConfigStore(),
              build: 1,
              locale: locale,
            );
            addTearDown(rt.dispose);
            var calls = 0;
            final proxy = MockClient((request) async {
              calls++;
              expect(
                request.url,
                Uri.parse(
                  'https://us.openmuseai.com/v1/runtime/decisions/us-gray',
                ),
              );
              expect(request.headers['authorization'], 'Bearer local-$user');
              final params = jsonDecode(request.body);
              expect(params['ver'], '1.0.4');
              expect(params['channel'], 'Google Play');
              expect(params.containsKey('uid'), isFalse);
              final response = await client.post(
                Uri.http(
                  '127.0.0.1:${batch['port'] ?? 8792}',
                  '/v1/runtime/decisions/us-gray',
                ),
                headers: {
                  'authorization': 'Bearer local-$user',
                  'content-type': 'application/json',
                },
                body: request.body,
              );
              expect(response.statusCode, 200);
              return response;
            });
            await http.runWithClient(() async {
              final events = <bool>[];
              final gate = TaskConversationGate(
                rt,
                user,
                () async => 'local-$user',
                events.add,
              );
              addTearDown(gate.dispose);
              await gate.refresh();
              expect(calls, 1);
              expect(events, [user == 'a41b2401-63c2-4b21-8b11-000000001001']);
            }, () => proxy);
          },
        );
      }
    }
    for (final x in batch['samples']) {
      test('signed delivery ${x['scope']} ${x['uid']}', () async {
        Future<bool?> check({
          String? subject,
          String? nonce,
          DateTime? at,
          String? jws,
        }) async => (await readTaskDecision(
          jws: jws ?? x['jws'],
          verifier: verifier,
          subject: subject ?? x['uid'],
          nonce: nonce ?? x['nonce'],
          scope: x['scope'],
          now: at ?? DateTime.now().toUtc(),
        )).enabled;
        expect(await check(), x['expected']);
        await expectLater(check(subject: 'other'), throwsFormatException);
        await expectLater(check(nonce: 'other'), throwsFormatException);
        await expectLater(
          check(at: DateTime.now().toUtc().add(const Duration(hours: 1))),
          throwsFormatException,
        );
        final parts = (x['jws'] as String).split('.');
        parts[1] = base64Url.encode(utf8.encode('{}')).replaceAll('=', '');
        await expectLater(check(jws: parts.join('.')), throwsFormatException);
      });
    }
  }
}
