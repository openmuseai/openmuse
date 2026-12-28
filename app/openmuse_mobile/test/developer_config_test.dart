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
      await tester.enterText(find.byType(TextField), 'moduleId');
      await tap('Find');
      expect(find.text('1/1'), findsOneWidget);
      await tap('IDs');
      expect(find.textContaining(taskConversationKey), findsWidgets);
    },
  );
}
