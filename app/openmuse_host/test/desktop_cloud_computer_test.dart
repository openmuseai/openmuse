import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openmuse_host/src/host/cloud_computer_plugin.dart';
import 'package:openmuse_host/src/host/openmuse_app.dart';
import 'package:openmuse_host/src/host/workspace_controller.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';

void main() {
  testWidgets(
    'Desktop restores a remote task and sends to its existing lease',
    (tester) async {
      final auth = _Auth();
      final calls = <(String, String, String?)>[];
      final frames = StreamController<List<int>>();
      final plugin = DesktopCloudComputerPlugin(
        authentication: auth,
        cloudOrigin: Uri.parse('https://cloud.example.test'),
      );
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final root = Directory.systemTemp.createTempSync(
        'desktop-cloud-computer-',
      );
      addTearDown(() => root.delete(recursive: true));
      final registry = OpenMusePluginRegistry(
        context: OpenMusePluginContext(
          executeHostCommand: (_, _) async => null,
        ),
      );
      registry.install(plugin);
      await registry.activate(plugin.descriptor.id);
      final workspace = LocalWorkspaceController(
        rootPath: root.path,
        initialResources: const [],
        resourceInspector: (resource) async => resource,
      );
      final render = OpenMuseHostApp(registry: registry, workspace: workspace);
      http.StreamedResponse response(Object body, [int status = 200]) =>
          http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode(body))),
            status,
          );
      final task = {
        'id': 'shared-task',
        'workspaceId': 'shared-workspace',
        'title': 'Task started on Mobile',
        'active': true,
      };
      final client = MockClient.streaming((request, body) async {
        final path = request.url.path.replaceFirst(
          '/api/openmuse/remote-agent/v1',
          '',
        );
        calls.add((request.method, path, request.headers['authorization']));
        final subject = request.headers['authorization'];
        switch ((request.method, path)) {
          case ('GET', '/workspaces'):
            return response({
              'recipient': 'fixture',
              'workspaces': [
                {'id': 'shared-workspace', 'title': 'Shared test workspace'},
              ],
            });
          case ('GET', '/tasks'):
            return response({
              'tasks': subject == 'Bearer alice' ? [task] : [],
            });
          case ('GET', '/tasks/shared-task'):
            expect(subject, 'Bearer alice');
            return response({
              ...task,
              'activeLeaseRef': 'existing-lease',
              'events': [
                {
                  'seq': 1,
                  'method': 'assistant.text',
                  'params': {'text': 'Shared answer'},
                },
                {
                  'seq': 2,
                  'method': 'session.idle',
                  'params': <String, Object?>{},
                },
              ],
            });
          case ('GET', '/leases/existing-lease/events'):
            expect(request.url.queryParameters['after'], '2');
            return http.StreamedResponse(frames.stream, 200);
          case ('POST', '/leases/existing-lease/prompt'):
            expect(jsonDecode(utf8.decode(await body.toBytes())), {
              'text': 'Continue from Desktop',
            });
            return response({}, 202);
          default:
            throw StateError('Unexpected request ${request.method} $path');
        }
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(render);
        await tester.tap(
          find.byKey(const ValueKey('desktop-cloud-computer.open')),
        );
        await tester.pumpAndSettle();
        expect(calls, isEmpty);

        auth.use('alice');
        await tester.pumpAndSettle();
        expect(find.text('Task started on Mobile'), findsOneWidget);
        expect(find.text('Shared answer'), findsOneWidget);
        final workspacePicker = find.byKey(
          const ValueKey('desktop-cloud-computer.workspace'),
        );
        expect(workspacePicker.hitTestable(), findsOneWidget);
        expect(tester.getSize(workspacePicker).width, greaterThan(0));
        expect(
          calls,
          contains(('GET', '/leases/existing-lease/events', 'Bearer alice')),
        );

        await tester.enterText(
          find.byKey(const ValueKey('dsh-native.composer')),
          'Continue from Desktop',
        );
        await tester.tap(find.byKey(const ValueKey('dsh-native.send')));
        await tester.pumpAndSettle();
        expect(
          calls,
          contains(('POST', '/leases/existing-lease/prompt', 'Bearer alice')),
        );
        expect(calls.where((call) => call.$1 == 'POST').length, 1);

        auth.use(null);
        await tester.pumpAndSettle();
        expect(find.text('Shared answer'), findsNothing);
        auth.use('bob');
        await tester.pumpAndSettle();
        expect(find.text('Task started on Mobile'), findsNothing);
        expect(calls.last, ('GET', '/tasks', 'Bearer bob'));
        expect(calls.where((call) => call.$1 == 'DELETE'), isEmpty);
        await tester.pumpWidget(const SizedBox.shrink());
      }, () => client);
      await plugin.deactivate();
      unawaited(frames.close());
      await tester.pump(const Duration(seconds: 33));
      auth.dispose();
    },
  );
}

final class _Auth extends ChangeNotifier
    implements OpenMuseAuthenticationController {
  String? _subject;

  void use(String? subject) {
    _subject = subject;
    notifyListeners();
  }

  @override
  OpenMuseAuthenticationSnapshot get snapshot {
    final subject = _subject;
    return subject == null
        ? const OpenMuseAuthenticationSnapshot.signedOut()
        : OpenMuseAuthenticationSnapshot(
            phase: OpenMuseAuthenticationPhase.authenticated,
            identity: OpenMuseAuthenticatedIdentity(
              subject: subject,
              email: '',
            ),
          );
  }

  @override
  Future<String?> accessToken({bool forceRefresh = false}) async => _subject;

  @override
  Future<void> restore() async {}

  @override
  Future<void> signInWithPassword(String email, String password) async =>
      use(email);

  @override
  Future<void> signOut() async => use(null);
}
