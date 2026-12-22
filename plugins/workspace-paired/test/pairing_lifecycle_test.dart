import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_workspace_paired/openmuse_workspace_paired.dart';

void main() {
  late PairedDesktopGateway gateway;
  late PairedDesktopClient client;
  late PairedDesktopMobileController controller;
  late Completer<void> waiting;
  late Completer<void> resume;
  late String account;
  late int attempts;
  late Uri endpoint;
  late int writes;
  late Completer<void> startedRead;
  late Completer<void> finishRead;

  setUp(() async {
    account = 'first';
    attempts = 0;
    endpoint = Uri.parse('http://127.0.0.1:9000/');
    writes = 0;
    startedRead = Completer<void>();
    finishRead = Completer<void>();
    waiting = Completer<void>();
    resume = Completer<void>();
    gateway = PairedDesktopGateway(
      currentAccountRef: () => account,
      validateToken: (token) async => token,
      dshEndpoint: () async {
        if (++attempts == 1) {
          waiting.complete();
          await resume.future;
        }
        return endpoint;
      },
      workspaceRef: 'openmuse.local.default',
      workspaceTitle: 'Workspace',
      port: 0,
      workspaceMirror: (_) async {
        startedRead.complete();
        await finishRead.future;
        return {
          'mounts': ['private'],
        };
      },
      workspaceMirrorAction: (_) async {
        writes++;
        return {'ok': true};
      },
    );
    await gateway.start();
    gateway.armPairing();
    client = PairedDesktopClient(
      origin: gateway.origin!,
      accessToken: () async => account,
      deviceRef: 'phone',
      allowInsecureLoopback: true,
    );
    controller = PairedDesktopMobileController.direct(client);
  });
  tearDown(() async {
    if (!finishRead.isCompleted) finishRead.complete();
    if (!resume.isCompleted) resume.complete();
    controller.dispose();
    await gateway.stop();
  });

  test('disconnect drops a late successful pairing', () async {
    final pending = controller.pair(gateway.pairingCode!);
    await waiting.future;
    controller.disconnect();
    resume.complete();
    expect(await pending, isFalse);
    expect(controller.snapshot.connection, isNull);
    expect(controller.snapshot.failureMessage, isNull);
  });

  test('account change while preparing Desktop prevents a new grant', () async {
    final pending = client.connectSameAccount(targetDeviceRef: 'desktop.local');
    await waiting.future;
    account = 'second';
    resume.complete();
    await expectLater(pending, throwsA(isA<PairedDesktopFailure>()));
  });

  test('late failure cannot replace the next successful pairing', () async {
    final pending = controller.pair(gateway.pairingCode!);
    await waiting.future;
    controller.disconnect();
    account = 'second';
    gateway.armPairing();
    expect(await controller.pair(gateway.pairingCode!), isTrue);
    final next = controller.snapshot.connection;
    resume.complete();
    expect(await pending, isFalse);
    expect(controller.snapshot.connection, same(next));
    expect(controller.snapshot.failureMessage, isNull);
  });
  test(
    'revoking a pending grant survives returning to the same account',
    () async {
      final pending = client.connectSameAccount(
        targetDeviceRef: 'desktop.local',
      );
      await waiting.future;
      gateway.revokeGrants();
      resume.complete();
      await expectLater(pending, throwsA(isA<PairedDesktopFailure>()));
      expect(gateway.pairingCode, isNull);
      expect(
        (await client.connectSameAccount(
          targetDeviceRef: 'desktop.local',
        )).accountRef,
        account,
      );
    },
  );

  test(
    'revocation discards read result and denies a stale write before dispatch',
    () async {
      resume.complete();
      final first = await client.connectSameAccount(
        targetDeviceRef: 'desktop.local',
      );
      final http = HttpClient();
      addTearDown(() => http.close(force: true));
      final get = await http.getUrl(
        gateway.origin!.resolve(
          '/openmuse/workspace-mirror/v1?operation=mounts&workspaceRef=openmuse.local.default',
        ),
      );
      get.cookies.add(Cookie('OpenMuse-Paired', first.grantRef));
      final pending = get.close();
      await startedRead.future;
      gateway.revokeGrants();
      finishRead.complete();
      final response = await pending;
      expect(response.statusCode, HttpStatus.unauthorized);
      expect(
        await response.transform(systemEncoding.decoder).join(),
        isNot(contains('private')),
      );
      final fresh = await client.connectSameAccount(
        targetDeviceRef: 'desktop.local',
      );
      Future<int> write(String grant) async {
        final post = await http.postUrl(
          gateway.origin!.resolve('/openmuse/workspace-mirror/action/v1'),
        );
        post.cookies.add(Cookie('OpenMuse-Paired', grant));
        post.headers.contentType = ContentType.json;
        post.write(
          '{"workspaceRef":"openmuse.local.default","operation":"new-folder","name":"sample"}',
        );
        final res = await post.close();
        await res.drain<void>();
        return res.statusCode;
      }

      expect(await write(first.grantRef), HttpStatus.unauthorized);
      expect(writes, 0);
      expect(await write(fresh.grantRef), HttpStatus.ok);
      expect(writes, 1);
    },
  );
  test('revocation closes an active WebSocket in both directions', () async {
    final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => upstream.close(force: true));
    endpoint = Uri.parse('http://127.0.0.1:${upstream.port}/');
    final upstreamClosed = Completer<void>();
    upstream.listen((request) async {
      final peer = await WebSocketTransformer.upgrade(request);
      peer.listen(peer.add, onDone: upstreamClosed.complete);
    });
    resume.complete();
    final first = await client.connectSameAccount(
      targetDeviceRef: 'desktop.local',
    );
    final socket = await WebSocket.connect(
      gateway.origin!.replace(scheme: 'ws', path: '/events').toString(),
      headers: {HttpHeaders.cookieHeader: 'OpenMuse-Paired=${first.grantRef}'},
    );
    addTearDown(socket.close);
    final received = Completer<void>();
    final closed = Completer<void>();
    socket.listen((message) {
      expect(message, 'echo');
      received.complete();
    }, onDone: closed.complete);
    socket.add('echo');
    await received.future.timeout(const Duration(seconds: 4));
    gateway.revokeGrants();
    await Future.wait([
      upstreamClosed.future,
      closed.future,
    ]).timeout(const Duration(seconds: 4));
  });
}
