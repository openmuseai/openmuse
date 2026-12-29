import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:muse_dsh_conversation_protocol/muse_dsh_conversation_protocol.dart';
import 'package:openmuse_workspace_paired/openmuse_workspace_paired.dart';

// Isolated local DSH configured with an offline test provider. No user data.
void main() {
  final config = Platform.environment['OPENMUSE_ATTACHMENT_TEST_CONFIG'];
  test(
    'paired Desktop accepts a verified batch and reads the fixture',
    () async {
      final runtime = jsonDecode(await File(config!).readAsString());
      final upstream = Uri.parse(runtime['dshEndpoint']);
      expect(upstream.host, '127.0.0.1');
      final gateway = PairedDesktopGateway(
        currentAccountRef: () => runtime['account'],
        validateToken: (token) async =>
            token == runtime['accessToken'] ? runtime['account'] : null,
        dshEndpoint: () async => upstream,
        nativeApiToken: runtime['bridgeToken'],
        workspaceRef: 'openmuse.local.default',
        workspaceTitle: 'QA',
        port: 0,
      );
      await gateway.start();
      addTearDown(gateway.stop);
      final conn = await PairedDesktopClient(
        origin: gateway.origin!,
        accessToken: () async => runtime['accessToken'],
        deviceRef: 'mobile-1',
        allowInsecureLoopback: true,
      ).connectSameAccount(targetDeviceRef: 'desktop.local');
      final client = DshNativeGatewayClient(
        trace: conn.trace,
        origin: Uri.parse(conn.session.origin),
        bootstrapPath: conn.session.path,
        allowInsecureLoopback: true,
      );
      addTearDown(client.close);
      await client.initialize();
      await client.negotiate(DshNativeCapabilities.standard());
      final bytes = utf8.encode("OM_FIXTURE_78426\n${'a' * 300000}");
      final batch = TurnBatch([
        TurnSource('txt', bytes.length, () => Stream.value(bytes)),
      ], () => true);
      final marker = File.fromUri(
        File(config).parent.parent.uri.resolve('desk-read'),
      );
      expect(
        await marker.exists(),
        isFalse,
        reason: 'Use a clean QA directory per run.',
      );
      await client.prompt(
        sessionId: runtime['sessionId'],
        requestId: batch.id,
        inputs: batch,
        authorized: () => true,
        text: 'Read the first 24 bytes of this fixture.',
      );
      expect(await batch.reconcile(), isTrue);
      for (int i = 0; i < 60; i++) {
        if (await marker.exists()) break;
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      expect(await marker.readAsString(), 'ok');
      await Future<void>.delayed(const Duration(seconds: 1));
    },
    skip: config == null,
  );
}
