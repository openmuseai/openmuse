import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_workspace_paired/openmuse_workspace_paired.dart';

void main() {
  test(
    'outbound relay resumes after token refresh failure and re-login',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final attached = Completer<void>();
      WebSocket? peer;
      final serving = server.listen((request) async {
        expect(
          request.headers.value('authorization'),
          'Bearer restored-access',
        );
        final socket = await WebSocketTransformer.upgrade(request);
        peer = socket;
        socket.listen((data) {
          final hello = jsonDecode(data as String) as Map;
          expect(hello['deviceId'], 'desktop-test');
          socket.add(jsonEncode({'type': 'hello-ok'}));
        });
      });
      var tokenRequests = 0;
      final relay = DesktopOutboundRelay(
        attachUri: Uri.parse('ws://127.0.0.1:${server.port}/attach'),
        accessToken: () async {
          tokenRequests++;
          if (tokenRequests == 1)
            throw StateError('refresh temporarily failed');
          if (tokenRequests == 2) return null;
          return 'restored-access';
        },
        deviceId: 'desktop-test',
        localGateway: () => Uri.parse('http://127.0.0.1:13180'),
        publicOrigin: Uri.parse('https://relay.example.test'),
        random: Random(1),
      );
      relay.onChanged = () {
        if (relay.phase == DesktopRelayPhase.attached &&
            !attached.isCompleted) {
          attached.complete();
        }
      };
      try {
        await relay.start();
        await attached.future.timeout(const Duration(seconds: 8));
        expect(tokenRequests, 3);
        expect(relay.phase, DesktopRelayPhase.attached);
      } finally {
        await relay.stop();
        await peer?.close();
        await serving.cancel();
        await server.close(force: true);
      }
    },
  );
  test(
    'account change drops late credentials and reattaches with a fresh session',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final first = Completer<String?>();
      final connected = Completer<void>();
      final reconnected = Completer<void>();
      final previousClosed = Completer<void>();
      final seen = <String?>[];
      final serving = server.listen((request) async {
        final key = request.headers.value(HttpHeaders.authorizationHeader);
        seen.add(key);
        final peer = await WebSocketTransformer.upgrade(request);
        peer.listen(
          (_) {
            peer.add(jsonEncode({'type': 'hello-ok'}));
          },
          onDone: () {
            if (key == 'Bearer second') previousClosed.complete();
          },
        );
      });
      var requests = 0;
      final relay = DesktopOutboundRelay(
        attachUri: Uri.parse('ws://127.0.0.1:${server.port}/attach'),
        accessToken: () async {
          requests++;
          if (requests == 1) return first.future;
          return requests == 2 ? 'second' : 'third';
        },
        deviceId: 'desktop-test',
        localGateway: () => null,
        publicOrigin: Uri.parse('https://relay.example.test'),
      );
      relay.onChanged = () {
        if (relay.phase != DesktopRelayPhase.attached) return;
        if (!connected.isCompleted) {
          connected.complete();
        } else {
          reconnected.complete();
        }
      };
      try {
        await relay.start();
        relay.accountChanged();
        first.complete('stale');
        await connected.future.timeout(const Duration(seconds: 4));
        relay.accountChanged();
        await Future.wait([
          previousClosed.future,
          reconnected.future,
        ]).timeout(const Duration(seconds: 4));
        expect(seen, ['Bearer second', 'Bearer third']);
        expect(relay.phase, DesktopRelayPhase.attached);
      } finally {
        await relay.stop();
        await serving.cancel();
        await server.close(force: true);
      }
    },
  );
}
