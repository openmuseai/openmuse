import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:muse_dsh_conversation_protocol/muse_dsh_conversation_protocol.dart';
import 'package:test/test.dart';

void main() {
  test('a late 401 cannot clear a renewed session cookie', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final client = DshNativeGatewayClient(
      origin: Uri.parse('http://127.0.0.1:${server.port}'),
      bootstrapPath: '/bootstrap',
      allowInsecureLoopback: true,
    );
    addTearDown(() => server.close(force: true));
    addTearDown(client.close);
    final pending = Completer<HttpRequest>();
    var bootstraps = 0;
    var reads = 0;
    var preservedOtherCookie = false;
    server.listen((request) async {
      final response = request.response;
      if (request.uri.path == '/bootstrap') {
        bootstraps++;
        response.cookies.add(Cookie('session', 'renewed'));
      } else if (++reads == 1) {
        pending.complete(request);
        return;
      } else if (request.cookies.any(
        (c) => c.name == 'session' && c.value == 'renewed',
      )) {
        preservedOtherCookie = request.cookies.any(
          (c) => c.name == 'locale' && c.value == 'en',
        );
        response.write('{"items":[]}');
      } else {
        response.statusCode = HttpStatus.unauthorized;
      }
      await response.close();
    });

    final delayed = client.listWorkspaces();
    final stale = (await pending.future).response;
    expect(await client.listSessions(), isEmpty);
    stale.statusCode = HttpStatus.unauthorized;
    stale.cookies.add(Cookie('session', '')..maxAge = 0);
    stale.cookies.add(Cookie('locale', 'en'));
    await stale.close();
    expect(await delayed, isEmpty);
    expect(await client.listSessions(), isEmpty);
    expect(bootstraps, 1);
    expect(reads, 5);
    expect(preservedOtherCookie, isTrue);
  });

  test('a restarted host renews cookies once for concurrent reads', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var generation = 1, bootstraps = 0;
    server.listen((request) async {
      final response = request.response;
      response.headers.contentType = ContentType.json;
      if (request.uri.path == '/bootstrap') {
        bootstraps++;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        response.cookies.add(Cookie('session', '$generation'));
        response.write('{}');
      } else if (!request.cookies.any(
        (c) => c.name == 'session' && c.value == '$generation',
      )) {
        response.statusCode = 401;
        response.write('unauthorized');
      } else if (request.uri.path.endsWith('/hello')) {
        response.write(
          jsonEncode({
            'protocolVersion': 1,
            'dshVersion': DshGatewayHello.supportedDshVersion,
            'capabilities': [],
            'compatibility': {
              'nativeConversationCompatible': true,
              'fallbackRequired': false,
              'unsupportedPlugins': [],
            },
          }),
        );
      } else {
        response.write('{"items":[]}');
      }
      await response.close();
    });
    final client = DshNativeGatewayClient(
      origin: Uri.parse('http://127.0.0.1:${server.port}'),
      bootstrapPath: '/bootstrap',
      allowInsecureLoopback: true,
    );
    addTearDown(client.close);
    addTearDown(() => server.close(force: true));
    await client.initialize();
    generation++;
    await Future.wait([client.listSessions(), client.listWorkspaces()]);
    expect(bootstraps, 2);
  });

  test(
    'follow reconnects after host cookie rotation before first frame',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var generation = 1, bootstraps = 0;
      server.listen((request) async {
        final response = request.response;
        if (request.uri.path == '/bootstrap') {
          bootstraps++;
          response.cookies.add(Cookie('session', '$generation'));
          response.write('{}');
        } else if (!request.cookies.any(
          (c) => c.name == 'session' && c.value == '$generation',
        )) {
          response.statusCode = 401;
          response.write('unauthorized');
        } else if (request.uri.path.endsWith('/hello')) {
          response.write(
            jsonEncode({
              'protocolVersion': 1,
              'dshVersion': DshGatewayHello.supportedDshVersion,
              'capabilities': [],
              'compatibility': {
                'nativeConversationCompatible': true,
                'fallbackRequired': false,
                'unsupportedPlugins': [],
              },
            }),
          );
        } else {
          response.headers.contentType = ContentType('text', 'event-stream');
          response.write(
            'data: ${jsonEncode({
              'type': 'snapshot',
              'header': {'id': 'fixture'},
              'cursor': 0,
              'projections': {},
              'records': [],
            })}\n\n',
          );
        }
        await response.close();
      });
      final client = DshNativeGatewayClient(
        origin: Uri.parse('http://127.0.0.1:${server.port}'),
        bootstrapPath: '/bootstrap',
        allowInsecureLoopback: true,
      );
      addTearDown(client.close);
      addTearDown(() => server.close(force: true));
      await client.initialize();
      generation++;
      expect(await client.follow('fixture').first, isA<DshSnapshotFrame>());
      expect(bootstraps, 2);
    },
  );

  test(
    '401 recovery is bounded and never retries writes or forbidden reads',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var bootstraps = 0, commands = 0, reads = 0, status = 401;
      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        if (request.uri.path == '/bootstrap') {
          bootstraps++;
          request.response.write('{}');
        } else {
          if (request.method == 'POST') {
            commands++;
          } else {
            reads++;
          }
          request.response.statusCode = status;
          request.response.write('{"error":"denied"}');
        }
        await request.response.close();
      });
      final client = DshNativeGatewayClient(
        origin: Uri.parse('http://127.0.0.1:${server.port}'),
        bootstrapPath: '/bootstrap',
        allowInsecureLoopback: true,
      );
      addTearDown(client.close);
      addTearDown(() => server.close(force: true));
      await expectLater(
        client.createSession(workspaceId: 'fixture'),
        throwsA(isA<DshNativeGatewayException>()),
      );
      expect(commands, 1);
      expect(bootstraps, 0);
      await expectLater(
        client.listSessions(),
        throwsA(isA<DshNativeGatewayException>()),
      );
      expect(reads, 2);
      expect(bootstraps, 1);
      status = 403;
      await expectLater(
        client.listSessions(),
        throwsA(isA<DshNativeGatewayException>()),
      );
      expect(reads, 3);
      expect(bootstraps, 1);
    },
  );
}
