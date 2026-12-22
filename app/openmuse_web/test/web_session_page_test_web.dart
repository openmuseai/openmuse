import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openmuse_auth_gotrue/openmuse_auth_gotrue_web.dart';
import 'package:openmuse_host_shell/openmuse_host_shell.dart';
import 'package:openmuse_remote_agent/openmuse_remote_agent.dart'
    show remoteAgentEnabled;
import 'package:openmuse_resource_center/openmuse_resource_center.dart';
import 'package:openmuse_web/auth/browser_auth.dart';
import 'package:openmuse_web/workbench/browser_paired_client.dart';
import 'package:openmuse_web/workbench/web_session_page.dart';

void main() {
  testWidgets('device discovery failure stays inside the workbench', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final store = MemoryAuthSessionStore();
    await store.write(
      GoTrueSession(
        accessToken: 'fixture-access',
        refreshToken: 'fixture-refresh',
        expiresAt: DateTime.now().add(const Duration(hours: 1)),
        user: const GoTrueUser(
          id: 'fixture-user',
          email: 'person@example.test',
        ),
      ),
    );
    final auth = GoTrueAuthenticationController(
      provider: BrowserGoTrueProvider(
        origin: Uri.parse('https://auth.example.test/gotrue'),
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'access_token': 'fixture-renewed',
              'refresh_token': 'fixture-refresh',
              'expires_in': 3600,
              'user': {'id': 'fixture-user', 'email': 'person@example.test'},
            }),
            200,
          ),
        ),
      ),
      store: store,
    );
    await auth.restore();
    final paired = BrowserPairedClient(
      authentication: auth,
      origin: Uri.parse('https://web.example.test'),
      client: MockClient((_) async => http.Response('unauthorized', 401)),
    );
    var documentAttempts = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildOpenMuseTheme(),
        home: WebSessionPage(
          authentication: auth,
          pairedClient: paired,
          openCloudDocuments:
              ({
                required authentication,
                required origin,
                required presentEditor,
              }) async {
                documentAttempts++;
                throw const ResourceFailure('SOURCE_UNAVAILABLE');
              },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('OpenMuse'), findsOneWidget);
    expect(find.byType(AppBar), findsNothing);
    expect(find.text('重试协作文档'), findsOneWidget);

    expect(find.text('Blank page'), findsOneWidget);
    if (remoteAgentEnabled) {
      expect(
        find.byKey(const ValueKey('unified-device-selector')),
        findsOneWidget,
      );
      expect(find.text('连接 Desktop 后使用 DSH'), findsNothing);
    } else {
      expect(find.text('刷新并重连'), findsOneWidget);
      expect(find.text('连接 Desktop 后使用 DSH'), findsOneWidget);
      expect(find.textContaining('授权已失效'), findsOneWidget);
    }
    expect(documentAttempts, 1);
    await tester.tap(find.byKey(const ValueKey('web-cloud-documents-load')));
    await tester.pumpAndSettle();
    expect(documentAttempts, 2);
    // The independent document catalog has its own bounded network timeout.
    // Advance it and dispose the Host so this test leaves no pending work.
    await tester.pump(const Duration(seconds: 21));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    paired.close();
    auth.dispose();
  });
}
