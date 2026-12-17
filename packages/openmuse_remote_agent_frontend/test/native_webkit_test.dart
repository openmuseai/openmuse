import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:openmuse_remote_agent/openmuse_remote_agent.dart';
import 'package:openmuse_remote_agent_frontend/openmuse_remote_agent_frontend.dart';
import 'package:openmuse_remote_agent_frontend/src/loopback.dart';

class _RealHttp extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'native WebKit renders the canonical UI through the real Desktop carrier',
    () async {
      final temporary = await Directory.systemTemp.createTemp(
        'openmuse-webkit-',
      );
      addTearDown(() => temporary.delete(recursive: true));
      final compiled = await Process.run('swiftc', [
        'test/support/native_webkit.swift',
        '-o',
        '${temporary.path}/probe',
      ]);
      expect(compiled.exitCode, 0, reason: compiled.stderr.toString());
      final gateway = await Process.start('node', [
        '../../web/dsh-pane/test/support/gateway-process.mjs',
      ]);
      // Keep draining the fixture's stdout after the startup record.
      // Cancelling the pipe on the first line kills Node on its next log.
      final lines = gateway.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .asBroadcastStream();
      final line = await lines.first;
      final origin = (jsonDecode(line) as Map)['origin'] as String;
      final errors = gateway.stderr.drain<void>();
      addTearDown(() async {
        await gateway.stdin.close();
        await gateway.exitCode;
        await errors;
      });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMessageHandler('flutter/assets', (message) async {
            final name = utf8.decode(
              message!.buffer.asUint8List(
                message.offsetInBytes,
                message.lengthInBytes,
              ),
            );
            const prefix = 'packages/openmuse_remote_agent_frontend/';
            if (!name.startsWith(prefix)) return null;
            return ByteData.sublistView(
              await File(name.substring(prefix.length)).readAsBytes(),
            );
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMessageHandler('flutter/assets', null),
      );
      await http.runWithClient(() async {
        final controller = RemoteAgentController(
          endpoint: RemoteAgentEndpoint(
            Uri.parse(origin),
            ({bool forceRefresh = false}) async =>
                'fixture-account-alice-000000000000',
          ),
        );
        await controller.load();
        final bridge = RemoteAgentFrontendBridge(
          controller: controller,
          approve: (_) async => true,
          openResource: (_) async {},
        );
        final server = await DshFrontendLoopback.start(bridge);
        try {
          final probe = await Process.run('${temporary.path}/probe', [
            server.launchUrl.toString(),
            bridge.snapshot['sessionId'] as String,
          ]);
          expect(probe.exitCode, 0, reason: '${probe.stdout}\n${probe.stderr}');
          final report = jsonDecode(probe.stdout.toString().trim()) as Map;
          expect(report['passed'], true);
          expect(
            controller.transcriptEvents.any(
              (e) => e['clientRequestId'] == 'native-webkit-request',
            ),
            true,
          );
          const output = String.fromEnvironment('NATIVE_WEBKIT_REPORT');
          if (output.isNotEmpty)
            await File(output).writeAsString(jsonEncode(report));
        } finally {
          await server.close();
          bridge.dispose();
          controller.dispose();
        }
      }, () => IOClient(_RealHttp().createHttpClient(null)));
    },
    skip: !Platform.isMacOS,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
