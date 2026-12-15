import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:muse_dsh_conversation_protocol/muse_dsh_conversation_protocol.dart';
import 'package:openmuse_dsh_plugin/openmuse_dsh_plugin.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  final env = Platform.environment;
  test(
    'local DSH receives a managed answer and settles the existing account wallet',
    () async {
      final home = await Directory.systemTemp.createTemp(
        'managed-desktop-e2e-',
      );
      final workspace = await Directory('${home.path}/workspace').create();
      final account = ManagedModelAccount(
        origin: Uri.parse(env['MG104_DESKTOP_PLATFORM_ORIGIN']!),
        accessToken: () async => env['MG104_DESKTOP_ACCOUNT_TOKEN'],
        subject: () => env['MG104_DESKTOP_ACCOUNT_SUBJECT'],
        allowInsecureLoopback: true,
      );
      final supervisor = DshSidecarSupervisor(
        environment: {
          'PATH': env['PATH']!,
          'HOME': home.path,
          'DSH_HOME': '${home.path}/conversation',
          'OPENMUSE_DSH_CLI': env['MG104_DESKTOP_DSH_CLI']!,
        },
        managedAccount: account,
      );
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 3);
      addTearDown(() async {
        client.close(force: true);
        await supervisor.stop();
        supervisor.dispose();
        if (await home.exists()) await home.delete(recursive: true);
      });
      await supervisor.ensureStarted();
      expect(supervisor.endpoint, isNull);
      expect(supervisor.managedQuote, isNotNull);
      await supervisor.approveManagedModel();
      expect(supervisor.state, DshSidecarState.ready);
      final openingBalance = int.parse(supervisor.managedWallet!.available);

      Future<HttpClientResponse> request(
        String method,
        String path, [
        Object? body,
      ]) async {
        final request = await client.openUrl(
          method,
          supervisor.endpoint!.resolve(path),
        );
        request.followRedirects = false;
        request.headers.set('x-openmuse-bridge-token', supervisor.bridgeToken);
        if (body != null) {
          request.headers.contentType = ContentType.json;
          request.write(jsonEncode(body));
        }
        final response = await request.close();
        expect(response.statusCode, 200, reason: path.split('?').first);
        return response;
      }

      Future<dynamic> data(String path, Object value) async {
        return jsonDecode(
          await utf8.decoder.bind(await request('POST', path, value)).join(),
        );
      }

      final catalog = await data('/openmuse-bridge/workspaces', {
        'mounts': [workspace.path],
      });
      final session = await data('/openmuse-native/v1/session/create', {
        'workspaceId': catalog['items'][0]['workspaceId'],
      });
      final sessionId = session['sessionId'] as String;
      final events = await request(
        'GET',
        '/openmuse-native/v1/session/follow?sessionId=${Uri.encodeQueryComponent(sessionId)}',
      );
      final answer = Completer<void>();
      final feed = events
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
            if (!line.startsWith('data: ')) return;
            final event = jsonDecode(line.substring(6));
            final frame = DshFollowFrame.fromJson(jsonMap(event, 'SSE frame'));
            final records = switch (frame) {
              DshSnapshotFrame(:final records) => records,
              DshEventFrame(:final event) => [event],
              DshAssistantStreamFrame() => const <DshWireEvent>[],
            };
            for (final record in records) {
              final data = record.data;
              final reason = data['reason'];
              if (record.type == 'turn/end' &&
                  reason is Map &&
                  reason['kind'] == 'error') {
                if (!answer.isCompleted)
                  answer.completeError(
                    StateError(
                      'Managed turn failed: ${jsonEncode(data['reason'])}',
                    ),
                  );
              }
              if (record.type == 'assistant/message' &&
                  jsonEncode(data).contains(env['MG104_DESKTOP_E2E_MARKER']!)) {
                if (!answer.isCompleted) answer.complete();
              }
            }
          });
      addTearDown(feed.cancel);
      await data('/openmuse-native/v1/session/prompt', {
        'sessionId': sessionId,
        'requestId': 'managed-desktop-e2e',
        'mode': 'queue',
        'content': [
          {
            'type': 'text',
            'text':
                'Return exactly the word ${env['MG104_DESKTOP_E2E_MARKER']}. Use no tools.',
          },
        ],
      });
      await answer.future.timeout(const Duration(seconds: 65));
      final deadline = DateTime.now().add(const Duration(seconds: 30));
      var settled = false;
      do {
        final wallet = await account.wallet(
          env['MG104_DESKTOP_ACCOUNT_SUBJECT']!,
        );
        settled =
            wallet.reserved == '0' &&
            int.parse(wallet.available) < openingBalance;
        if (!settled)
          await Future<void>.delayed(const Duration(milliseconds: 150));
      } while (!settled && DateTime.now().isBefore(deadline));
      expect(settled, isTrue);
      expect(
        await File('${workspace.path}/openmuse-model.yml').exists(),
        isFalse,
      );
    },
    skip: env['MG104_DESKTOP_PLATFORM_ORIGIN'] == null,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
