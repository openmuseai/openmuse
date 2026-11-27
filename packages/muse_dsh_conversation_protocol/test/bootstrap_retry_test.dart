import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:muse_dsh_conversation_protocol/muse_dsh_conversation_protocol.dart';
import 'package:test/test.dart';

void main() {
  for (final status in [502, 401, 503]) {
    test(
      'bootstrap $status has bounded read recovery and respects authorization',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        var bootstrapRequests = 0, helloRequests = 0;
        server.listen((request) async {
          if (request.uri.path == '/u/fixture') {
            bootstrapRequests++;
            request.response.statusCode = status == 502 && bootstrapRequests > 1
                ? 200
                : status;
          } else {
            helloRequests++;
            request.response.headers.contentType = ContentType.json;
            request.response.write(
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
          }
          await request.response.close();
        });
        final client = DshNativeGatewayClient(
          origin: Uri.parse('http://127.0.0.1:${server.port}'),
          bootstrapPath: '/u/fixture',
          allowInsecureLoopback: true,
        );
        try {
          if (status == 502) {
            final hellos = await Future.wait([
              client.initialize(),
              client.initialize(),
            ]);
            expect(hellos.every((h) => h.contractSupported), true);
            expect(bootstrapRequests, 2);
            expect(helloRequests, 1);
          } else {
            await expectLater(
              client.initialize(),
              throwsA(
                isA<DshNativeGatewayException>().having(
                  (e) => e.statusCode,
                  'status',
                  status,
                ),
              ),
            );
            expect(bootstrapRequests, status == 401 ? 1 : 3);
            expect(helloRequests, 0);
          }
        } finally {
          client.close();
          await server.close(force: true);
        }
      },
    );
  }
  test('closing during bootstrap backoff prevents another request', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final retry = Completer<void>();
    final previous = ConnectionTrace.sink;
    ConnectionTrace.sink = (line) {
      if (line.contains('dsh.bootstrap_retry_wait') && !retry.isCompleted)
        retry.complete();
    };
    var requests = 0;
    server.listen((request) async {
      requests++;
      request.response.statusCode = 503;
      await request.response.close();
    });
    final client = DshNativeGatewayClient(
      origin: Uri.parse('http://127.0.0.1:${server.port}'),
      bootstrapPath: '/u/fixture',
      allowInsecureLoopback: true,
    );
    try {
      final pending = client.initialize();
      final assertion = expectLater(pending, throwsStateError);
      await retry.future.timeout(const Duration(seconds: 3));
      client.close();
      await assertion;
      expect(requests, 1);
    } finally {
      ConnectionTrace.sink = previous;
      client.close();
      await server.close(force: true);
    }
  });
}
