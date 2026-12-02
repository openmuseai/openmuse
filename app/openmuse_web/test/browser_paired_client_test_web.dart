import 'dart:convert';
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openmuse_auth_gotrue/openmuse_auth_gotrue_web.dart';
import 'package:openmuse_web/auth/browser_auth.dart';
import 'package:openmuse_web/workbench/browser_paired_client.dart';

void main() {
  test(
    'configured Cloud gateway prefix is used without rebinding the paired origin',
    () async {
      final store = MemoryAuthSessionStore();
      await store.write(
        GoTrueSession(
          accessToken: 'scoped-access',
          refreshToken: 'scoped-refresh',
          expiresAt: DateTime.now().add(const Duration(hours: 1)),
          user: const GoTrueUser(id: 'scoped-user', email: 'test@example.test'),
        ),
      );
      final auth = GoTrueAuthenticationController(
        provider: BrowserGoTrueProvider(
          origin: Uri.parse('https://auth.example.test'),
        ),
        store: store,
      );
      await auth.restore();
      final client = BrowserPairedClient(
        authentication: auth,
        origin: Uri.parse('https://web.example.test'),
        cloudOrigin: Uri.parse('https://web.example.test/cloud'),
        client: MockClient((request) async {
          expect(
            request.url.toString(),
            'https://web.example.test/cloud/api/muse/devices',
          );
          expect(request.headers['authorization'], 'Bearer scoped-access');
          return http.Response('{"code":0,"data":[]}', 200);
        }),
      );
      expect(await client.listDesktops(), isEmpty);
      expect(client.origin, Uri.parse('https://web.example.test'));
      client.close();
      auth.dispose();
    },
  );
  test(
    'authenticated device discovery creates a scoped Desktop grant',
    () async {
      final store = MemoryAuthSessionStore();
      await store.write(
        GoTrueSession(
          accessToken: 'access-fixture',
          refreshToken: 'refresh-fixture',
          expiresAt: DateTime.now().add(const Duration(hours: 1)),
          user: const GoTrueUser(
            id: 'account-fixture',
            email: 'person@example.test',
          ),
        ),
      );
      final auth = GoTrueAuthenticationController(
        provider: BrowserGoTrueProvider(
          origin: Uri.parse('https://auth.example.test/gotrue'),
          client: MockClient(
            (_) async => throw StateError('unexpected auth call'),
          ),
        ),
        store: store,
      );
      await auth.restore();
      final client = BrowserPairedClient(
        authentication: auth,
        origin: Uri.parse('https://web.example.test'),
        client: MockClient((request) async {
          if (request.url.path.startsWith('/u/')) {
            expect(request.headers['authorization'], isNull);
            return http.Response('<html></html>', 200);
          }
          expect(request.headers['authorization'], 'Bearer access-fixture');
          if (request.url.path == '/api/muse/devices') {
            return http.Response(
              jsonEncode({
                'code': 0,
                'data': [
                  {
                    'deviceId': 'desktop.fixture',
                    'displayName': 'Test Desktop',
                    'deviceKind': 'desktop',
                    'online': true,
                    'transportOrigin': 'https://link.example.test',
                    'capabilities': ['paired-desktop.transport'],
                  },
                  {
                    'deviceId': 'desktop.offline',
                    'displayName': 'Offline',
                    'deviceKind': 'desktop',
                    'online': false,
                    'transportOrigin': 'https://link.example.test',
                    'capabilities': ['paired-desktop.transport'],
                  },
                ],
              }),
              200,
            );
          }
          expect(request.url.path, '/v1/account/open');
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['targetDeviceRef'], 'desktop.fixture');
          expect(body['workspaceRef'], 'openmuse.local.default');
          expect(body['deviceRef'], startsWith('web.'));
          return http.Response(
            jsonEncode({
              'deviceRef': 'desktop.fixture',
              'workspaceRef': 'openmuse.local.default',
              'session': {'path': '/u/${'a' * 64}'},
            }),
            200,
          );
        }),
      );
      final desktops = await client.listDesktops();
      expect(desktops, hasLength(1));
      final connection = await client.connect(desktops.single);
      expect(connection.desktopRef, 'desktop.fixture');
      expect(connection.workspaceRef, 'openmuse.local.default');
      expect(connection.bootstrapPath, '/openmuse/dsh/');
    },
  );
  test(
    'Desktop bootstrap grants complete in selection order across one cookie jar',
    () async {
      final store = MemoryAuthSessionStore();
      await store.write(
        GoTrueSession(
          accessToken: 'fixture',
          refreshToken: 'fixture-refresh',
          expiresAt: DateTime.now().add(const Duration(hours: 1)),
          user: const GoTrueUser(id: 'fixture', email: 'test@example.test'),
        ),
      );
      final auth = GoTrueAuthenticationController(
        provider: BrowserGoTrueProvider(
          origin: Uri.parse('https://auth.example.test'),
        ),
        store: store,
      );
      await auth.restore();
      final firstBootstrap = Completer<http.Response>(),
          entered = Completer<void>(),
          order = <String>[];
      final client = BrowserPairedClient(
        authentication: auth,
        origin: Uri.parse('https://web.example.test'),
        client: MockClient((request) async {
          if (request.url.path.startsWith('/u/')) {
            order.add(
              request.url.path.endsWith('a' * 64)
                  ? 'bootstrap-a'
                  : 'bootstrap-b',
            );
            if (order.last == 'bootstrap-a') {
              entered.complete();
              return firstBootstrap.future;
            }
            return http.Response('', 200);
          }
          final target =
              (jsonDecode(request.body) as Map)['targetDeviceRef'] as String;
          order.add(target);
          return http.Response(
            jsonEncode({
              'deviceRef': target,
              'workspaceRef': 'workspace',
              'session': {
                'path': '/u/${(target == 'desktop-a' ? 'a' : 'b') * 64}',
              },
            }),
            200,
          );
        }),
      );
      final a = client.connect(
        const BrowserDesktopDevice(ref: 'desktop-a', name: 'A'),
      );
      final b = client.connect(
        const BrowserDesktopDevice(ref: 'desktop-b', name: 'B'),
      );
      await entered.future;
      expect(order, ['desktop-a', 'bootstrap-a']);
      firstBootstrap.complete(http.Response('', 200));
      expect((await a).desktopRef, 'desktop-a');
      expect((await b).desktopRef, 'desktop-b');
      expect(order, ['desktop-a', 'bootstrap-a', 'desktop-b', 'bootstrap-b']);
      client.close();
      auth.dispose();
    },
  );
}
