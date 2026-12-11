import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_remote_agent/openmuse_remote_agent.dart';
import 'package:openmuse_remote_agent_frontend/openmuse_remote_agent_frontend.dart';
import 'package:openmuse_remote_agent_frontend/src/loopback.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    // Flutter package tests are their own root app; reproduce the dependency
    // asset prefix used by the Desktop/Web app bundle from the actual files.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', (message) async {
          final name = utf8.decode(
            message!.buffer.asUint8List(
              message.offsetInBytes,
              message.lengthInBytes,
            ),
          );
          const prefix = 'packages/openmuse_remote_agent_frontend/assets/';
          if (!name.startsWith(prefix)) return null;
          final file = name.substring(prefix.length);
          if (!{
            'index.html',
            'entry.js',
            'entry.css',
            'bootstrap.js',
            'provenance.json',
          }.contains(file))
            return null;
          final bytes = await File('assets/$file').readAsBytes();
          return ByteData.sublistView(bytes);
        });
  });
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', null),
  );

  test(
    'loopback carrier authenticates bootstrap and limits origin, routes and semantic writes',
    () async {
      final controller = RemoteAgentController(
        endpoint: RemoteAgentEndpoint(
          Uri.parse('https://cloud.example.test'),
          ({bool forceRefresh = false}) async => 'fixture-access-token',
        ),
      );
      await http.runWithClient(
        controller.load,
        () => MockClient(
          (request) async => http.Response(
            jsonEncode(
              request.url.path.endsWith('/workspaces')
                  ? {
                      'recipient': 'fixture',
                      'workspaces': [
                        {'id': 'workspace', 'title': 'Cloud'},
                      ],
                    }
                  : {'tasks': []},
            ),
            200,
          ),
        ),
      );
      final bridge = RemoteAgentFrontendBridge(
        controller: controller,
        approve: (_) async => false,
        openResource: (_) async {},
      );
      final server = await DshFrontendLoopback.start(bridge),
          client = _RealHttp().createHttpClient(null);
      addTearDown(() async {
        client.close(force: true);
        await server.close();
        bridge.dispose();
        controller.dispose();
      });
      Future<HttpClientResponse> request(
        String path, {
        String method = 'GET',
        Cookie? cookie,
        String? origin,
        String? host,
        Object? body,
      }) async {
        final req = await client.openUrl(method, server.origin.resolve(path));
        req.followRedirects = false;
        if (cookie != null) req.cookies.add(cookie);
        if (origin != null) req.headers.set('origin', origin);
        if (host != null) req.headers.set('host', host);
        if (body != null) {
          req.headers.contentType = ContentType.json;
          req.write(jsonEncode(body));
        }
        return req.close();
      }

      var response = await request('/snapshot');
      expect(response.statusCode, 401);
      await response.drain<void>();
      response = await request(server.launchUrl.toString());
      expect(response.statusCode, 303);
      final cookie = response.cookies.single;
      expect(cookie.httpOnly, true);
      expect(cookie.sameSite, SameSite.strict);
      expect(response.headers.value('location'), '/');
      await response.drain<void>();
      response = await request('/', cookie: cookie);
      expect(response.statusCode, 200);
      final html = await utf8.decodeStream(response);
      expect(html, contains('bootstrap.js'));
      expect(html, isNot(contains('fixture-access-token')));
      response = await request('/snapshot', cookie: cookie);
      expect(response.statusCode, 200);
      final snapshot = await utf8.decodeStream(response);
      expect(snapshot, isNot(contains('fixture-access-token')));
      for (final path in [
        '/api/raw-rpc',
        '/../../etc/passwd',
        '/entry.js/../../etc/passwd',
      ]) {
        response = await request(path, cookie: cookie);
        expect(response.statusCode, 404);
        await response.drain<void>();
      }
      response = await request('/snapshot', cookie: cookie, host: 'other.test');
      expect(response.statusCode, 403);
      await response.drain<void>();
      response = await request(
        '/bridge',
        method: 'POST',
        cookie: cookie,
        origin: 'https://other.test',
        body: {
          'method': 'draft',
          'input': {'context': bridge.context, 'text': 'bad'},
        },
      );
      expect(response.statusCode, 403);
      await response.drain<void>();
      expect(controller.draft.text, isEmpty);
      response = await request(
        '/bridge',
        method: 'POST',
        cookie: cookie,
        body: {
          'method': 'draft',
          'input': {'context': bridge.context, 'text': 'bad'},
        },
      );
      expect(response.statusCode, 403);
      await response.drain<void>();
      response = await request(
        '/bridge',
        method: 'POST',
        cookie: cookie,
        origin: server.origin.toString(),
        body: {
          'method': 'rawRpc',
          'input': {'context': bridge.context},
        },
      );
      expect(response.statusCode, 400);
      await response.drain<void>();
      response = await request('/events', cookie: cookie);
      expect(response.statusCode, 200);
      expect(response.headers.contentType?.charset, 'utf-8');
      final first = await response
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first
          .timeout(const Duration(seconds: 3));
      expect(first, startsWith('data: '));
      expect((jsonDecode(first.substring(6)) as Map)['revision'], isA<int>());
      var notifications = 0;
      bridge.addListener(() => notifications++);
      response = await request(
        '/bridge',
        method: 'POST',
        cookie: cookie,
        origin: server.origin.toString(),
        body: {
          'method': 'draft',
          'input': {'context': bridge.context, 'text': 'Keep native draft'},
        },
      );
      expect(response.statusCode, 200);
      final result = jsonDecode(await utf8.decodeStream(response)) as Map;
      expect(result.containsKey('snapshot'), false);
      expect(controller.draft.text, 'Keep native draft');
      expect(notifications, 0);
    },
  );

  test(
    'retired bridge cannot leave a listening carrier after asynchronous start',
    () async {
      final controller = RemoteAgentController(
        endpoint: RemoteAgentEndpoint(
          Uri.parse('https://cloud.example.test'),
          ({bool forceRefresh = false}) async => null,
        ),
      );
      final bridge = RemoteAgentFrontendBridge(
        controller: controller,
        approve: (_) async => false,
        openResource: (_) async {},
      );
      final start = DshFrontendLoopback.start(bridge);
      bridge.dispose();
      await expectLater(start, throwsFlutterError);
      controller.dispose();
    },
  );
}

class _RealHttp extends HttpOverrides {}
