import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openmuse_i18n/openmuse_i18n.dart';
import 'package:openmuse_mobile/developer_config.dart';
import 'package:openmuse_mobile/mobile_plugins/mobile_my_page.dart';
import 'package:openmuse_mobile/task_conversation_gate.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'support/design_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  PackageInfo.setMockInitialValues(
    appName: 'OpenMuse',
    packageName: 'test',
    version: '1.0.4',
    buildNumber: '122802',
    buildSignature: '',
  );
  final release = jsonDecode(
    File(
      '../../packages/openmuse_runtime_config/assets/releases/overseas.json',
    ).readAsStringSync(),
  );
  test(
    'share excludes credentials, identities and arbitrary server parameters',
    () {
      final result = jsonDecode(
        diagnosticExport({
          'projectId': 'client',
          'moduleId': taskConversationKey,
          'configId': 10401,
          'sub': 'private',
          'nonce': 'private',
          'token': 'private',
          'params': {'data': 'private'},
        }),
      );
      expect(result, {
        'projectId': 'client',
        'moduleId': taskConversationKey,
        'configId': 10401,
      });
    },
  );
  test('viewer is a JSON list of nested configs without diagnostics', () {
    final data = {
      'scope': 'cn-test',
      'sub': 'hidden',
      'configurations': [
        {
          'configId': 10,
          'name': '对话',
          'config': {
            'params': {
              'nested': [false, 2],
            },
          },
          'trace': 'hidden',
        },
        {
          'configId': 12,
          'name': '预览',
          'config': {'enabled': true},
        },
      ],
    };
    final rows = visibleConfigurations(data);
    expect(rows.length, 2);
    expect(rows.first.keys, ['configId', 'name', 'config']);
    expect(jsonEncode(rows), isNot(contains('hidden')));
    expect(jsonDecode(jsonEncode(rows))[0]['config']['params']['nested'], [
      false,
      2,
    ]);
    expect(visibleConfigurations(null), isEmpty);
  });
  test('delivery version is bound to the selected region and environment', () {
    final data = <String, Object?>{
      'scope': 'us-production',
      'configId': 10401,
      'sequence': 3,
      'version': '1.0.4',
    };
    expect(deliveryVersion(data, 'us-production'), 'v3');
    expect(deliveryVersion(data, 'cn-production'), '—');
    expect(deliveryVersion(data, 'us-test'), '—');
    expect(deliveryVersion(null, 'us-production'), '—');
    data['scope'] = 'cn-gray';
    data['sequence'] = 11;
    expect(deliveryVersion(data, 'cn-gray'), 'v11');
    for (final bad in [null, 0, -1, '3', 1.2]) {
      data['sequence'] = bad;
      expect(deliveryVersion(data, 'cn-gray'), '—');
    }
  });
  testWidgets(
    'five taps unlock only in the internal build and retain service location',
    (tester) async {
      tester.view.physicalSize = const Size(360, 950);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final locale = OpenMuseLocaleController(initialTag: 'en');
      addTearDown(locale.dispose);
      final auth = DesignAuthentication();
      addTearDown(auth.dispose);
      final client = MockClient((_) async => http.Response('', 503));
      final rt = OpenMuseClientRuntime(
        bundle: DeploymentBundle.parse(
          jsonEncode(release['regions'][0]['bundle']),
        ),
        transport: HttpConfigTransport(client: client),
        store: MemoryConfigStore(),
        build: 1,
        locale: locale,
      );
      addTearDown(rt.dispose);
      final gate = http.runWithClient(
        () =>
            TaskConversationGate(rt, 'U1001', () async => 'local-test', (v) {}),
        () => client,
      );
      addTearDown(gate.dispose);
      await tester.pumpWidget(
        DesignHost(
          locale: locale,
          brightness: Brightness.light,
          home: MobileMyPage(
            configGate: gate,
            authentication: auth,
            themeMode: ThemeMode.system,
            onThemeMode: (_) {},
            workspaces: const [],
            deviceName: 'Desktop',
          ),
        ),
      );
      await tester.pumpAndSettle();
      final about = find.byKey(const ValueKey('my-about'));
      await tester.ensureVisible(about);
      await tester.pumpAndSettle();
      await tester.tap(about);
      await tester.pumpAndSettle();
      for (int i = 0; i < 4; i++) {
        await tester.tap(find.text('OpenMuse'));
        await tester.pump(const Duration(milliseconds: 80));
      }
      expect(find.text('Developer options'), findsNothing);
      await tester.tap(find.text('OpenMuse'));
      await tester.pumpAndSettle();
      expect(gate.unlocked, developerConfigBuild);
      if (!developerConfigBuild) {
        expect(find.text('Developer options'), findsNothing);
        return;
      }
      Future<void> tap(String name) async {
        await tester.tap(find.text(name));
        await tester.pumpAndSettle();
      }

      await tap('Developer options');
      await tap('Environments');
      await tap('Configuration environment');
      final before = rt.client.current.identity;
      expect(await gate.selectStage('arbitrary'), false);
      await tester.runAsync(() async {
        expect(await gate.selectStage('gray'), false);
      });
      await tester.pumpAndSettle();
      expect(gate.failed, true);
      expect(gate.scope, 'us-production');
      expect(rt.client.current.identity, before);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tap('Service environment');
      expect(find.text('Unavailable'), findsNWidgets(2));
      for (var i = 0; i < 2; i++) {
        await tester.pageBack();
        await tester.pumpAndSettle();
      }
      await tap('Online parameters');
      expect(find.text('Service region'), findsOneWidget);
      expect(find.text('Overseas'), findsOneWidget);
      expect(find.text('Production'), findsOneWidget);
      expect(find.text('Config version'), findsOneWidget);
      expect(find.text('v3'), findsOneWidget);
      expect(find.text('Bundled'), findsOneWidget);
      expect(find.textContaining('10401'), findsOneWidget);
      expect(find.textContaining('moduleId'), findsNothing);
      await tester.enterText(find.byType(TextField), '10401');
      await tap('Find');
      expect(find.text('1/1'), findsOneWidget);
      await tap('IDs');
      expect(find.textContaining(taskConversationKey), findsWidgets);
    },
  );
}
