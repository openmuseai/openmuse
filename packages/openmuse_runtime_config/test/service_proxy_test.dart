import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config_io.dart';

void main() {
  test('route validation rejects injected PAC or proxy credentials', () {
    for (final host in [
      'proxy; DIRECT',
      'user:password@proxy',
      'proxy\r\nX: y',
      '',
    ]) {
      expect(() => ServiceProxyRoute.http(host, 8080), throwsFormatException);
    }
    for (final port in [0, -1, 65536]) {
      expect(
        () => ServiceProxyRoute.http('localhost', port),
        throwsFormatException,
      );
    }
    expect(
      ServiceProxyRoute.resolve([
        ServiceProxyRoute.http('::1', 8080),
        const ServiceProxyRoute.direct(),
      ]),
      'PROXY [::1]:8080; DIRECT',
    );
    expect(
      () => ServiceProxyRoute.resolve([const ServiceProxyRoute.unavailable()]),
      throwsA(isA<SocketException>()),
    );
    expect(
      serviceNetworkOrigin(Uri.parse('wss://service.invalid/socket')),
      'https://service.invalid',
    );
  });

  test(
    'HTTPS proxy CONNECT preserves origin and starts TLS before credentials',
    () async {
      final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final observed = Completer<(String, List<int>)>();
      final subscription = proxy.listen((socket) {
        final header = <int>[];
        var connected = false;
        socket.listen((bytes) {
          if (!connected) {
            header.addAll(bytes);
            if (utf8.decode(header).endsWith('\r\n\r\n')) {
              connected = true;
              socket.write('HTTP/1.1 200 Connection Established\r\n\r\n');
            }
          } else {
            if (!observed.isCompleted) {
              observed.complete((utf8.decode(header), bytes));
            }
            socket.destroy();
          }
        });
      });
      final overrides = ServiceDnsOverrides(hosts: {});
      overrides.proxyRoutes = {
        'https://service.invalid': [
          ServiceProxyRoute.http('127.0.0.1', proxy.port),
        ],
      };
      final client = overrides.createHttpClient(null);
      try {
        await expectLater(
          () async {
            final request = await client.postUrl(
              Uri.parse('https://service.invalid/token'),
            );
            request.headers.set(
              'Authorization',
              'Bearer never-send-without-TLS',
            );
            request.write('never-send-private-body');
            await request.close();
          }().timeout(const Duration(seconds: 5)),
          throwsA(anything),
        );
        final (header, tls) = await observed.future.timeout(
          const Duration(seconds: 5),
        );
        expect(header, startsWith('CONNECT service.invalid:443 HTTP/1.1\r\n'));
        expect(header, isNot(contains('Authorization')));
        expect(tls.first, 22); // TLS handshake, not the HTTP request.
        expect(
          utf8.decode(tls, allowMalformed: true),
          isNot(contains('never-send')),
        );
      } finally {
        client.close(force: true);
        await subscription.cancel();
        await proxy.close();
      }
    },
  );

  test(
    'explicit proxy failure never falls through to a direct target',
    () async {
      final target = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var targetRequests = 0;
      final subscription = target.listen((request) {
        targetRequests++;
        request.response.close();
      });
      final closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final closedPort = closed.port;
      await closed.close();
      final origin = Uri.parse('https://127.0.0.1:${target.port}');
      final overrides = ServiceDnsOverrides(hosts: {});
      overrides.proxyRoutes = {
        origin.origin: [ServiceProxyRoute.http('127.0.0.1', closedPort)],
      };
      final client = overrides.createHttpClient(null);
      try {
        await expectLater(
          client.getUrl(origin).timeout(const Duration(seconds: 5)),
          throwsA(isA<SocketException>()),
        );
        expect(targetRequests, 0);
        // Existing clients use the refreshed policy instead of a captured copy.
        overrides.proxyRoutes = {
          origin.origin: const [ServiceProxyRoute.unavailable()],
        };
        await expectLater(
          client.getUrl(origin),
          throwsA(isA<SocketException>()),
        );
      } finally {
        client.close(force: true);
        await subscription.cancel();
        await target.close(force: true);
      }
    },
  );

  test('proxy installation preserves embedding overrides', () {
    final previous = HttpOverrides.current;
    final embedding = _EmbeddingOverrides();
    HttpOverrides.global = embedding;
    try {
      installServiceProxyRoutes({
        Uri.parse('https://service.invalid'): const [
          ServiceProxyRoute.direct(),
        ],
      });
      expect(identical(HttpOverrides.current, embedding), isTrue);
    } finally {
      HttpOverrides.global = previous;
    }
  });
}

final class _EmbeddingOverrides extends HttpOverrides {}
