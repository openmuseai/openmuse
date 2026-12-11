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
import 'package:openmuse_remote_agent_frontend/openmuse_remote_agent_frontend.dart';

void main() {
  testWidgets('retained cloud page pauses polling and catches up on return', (
    tester,
  ) async {
    final auth = _Auth();
    late RemoteAgentFrontendBridge bridge;
    final plugin = DesktopCloudComputerPlugin(
      authentication: auth,
      cloudOrigin: Uri.parse('https://cloud.example.test'),
      carrierBuilder: (_, value) {
        bridge = value;
        return const SizedBox.expand();
      },
    );
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final root = Directory.systemTemp.createTempSync('cloud-page-visibility-');
    addTearDown(() => root.delete(recursive: true));
    final registry = OpenMusePluginRegistry(
      context: OpenMusePluginContext(executeHostCommand: (_, _) async => null),
    );
    registry.install(plugin);
    registry.install(_OtherWorkspacePlugin());
    await registry.activate(plugin.descriptor.id);
    await registry.activate('test.other-workspace');
    final workspace = LocalWorkspaceController(
      rootPath: root.path,
      initialResources: const [],
      resourceInspector: (resource) async => resource,
    );
    addTearDown(workspace.dispose);
    var taskReads = 0;
    var completedElsewhere = false;
    final mutations = <String>[];
    final client = MockClient((request) async {
      expect(request.headers['authorization'], 'Bearer alice');
      final path = request.url.path.replaceFirst(
        '/api/openmuse/remote-agent/v1',
        '',
      );
      if (request.method != 'GET') mutations.add(request.method);
      final task = {
        'id': 'retired-task',
        'workspaceId': 'shared-workspace',
        'title': 'Retained cloud task',
        'active': false,
      };
      final Object body = switch (path) {
        '/workspaces' => {
          'recipient': 'fixture',
          'workspaces': [
            {'id': 'shared-workspace', 'title': 'Shared workspace'},
          ],
        },
        '/tasks' => {
          'tasks': [task],
        },
        '/tasks/retired-task' => {
          ...task,
          'activeLeaseRef': null,
          'events': [
            {
              'seq': 1,
              'method': 'assistant.text',
              'params': {'text': 'Earlier answer'},
            },
            {'seq': 2, 'method': 'session.idle', 'params': <String, Object?>{}},
            if (completedElsewhere) ...[
              {
                'seq': 3,
                'method': 'assistant.text',
                'params': {'text': 'Completed while hidden'},
              },
              {
                'seq': 4,
                'method': 'session.idle',
                'params': <String, Object?>{},
              },
            ],
          ],
        },
        _ => throw StateError('Unexpected request $path'),
      };
      if (path == '/tasks/retired-task') taskReads++;
      return http.Response(jsonEncode(body), 200);
    });
    await http.runWithClient(() async {
      auth.use('alice');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(
        OpenMuseHostApp(registry: registry, workspace: workspace),
      );
      await tester.tap(
        find.byKey(const ValueKey('desktop-cloud-computer.open')),
      );
      await tester.pumpAndSettle();
      expect(bridge.snapshot['records'].toString(), contains('Earlier answer'));
      expect(find.byType(RemoteAgentDshConversation), findsOneWidget);
      final visibleReads = taskReads;
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(taskReads, greaterThan(visibleReads));
      await bridge.request('draft', {
        'context': bridge.context,
        'text': 'Keep this draft',
      });

      await tester.tap(find.byKey(const ValueKey('other-workspace.open')));
      await tester.pumpAndSettle();
      expect(find.text('Another workspace page'), findsOneWidget);
      final hiddenReads = taskReads;
      completedElsewhere = true;
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(taskReads, hiddenReads);

      await tester.tap(
        find.byKey(const ValueKey('desktop-cloud-computer.open')),
      );
      await tester.pumpAndSettle();
      expect(taskReads, greaterThan(hiddenReads));
      expect(
        bridge.snapshot['records'].toString(),
        contains('Completed while hidden'),
      );
      expect(bridge.snapshot['draft'], 'Keep this draft');
      expect(mutations, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      final disposedReads = taskReads;
      await tester.pump(const Duration(seconds: 6));
      expect(taskReads, disposedReads);
    }, () => client);
    await plugin.deactivate();
    auth.dispose();
  });

  testWidgets(
    'Desktop restores a remote task and sends to its existing lease',
    (tester) async {
      final auth = _Auth();
      RemoteAgentFrontendBridge? bridge;
      final calls = <(String, String, String?)>[];
      final frames = StreamController<List<int>>();
      final plugin = DesktopCloudComputerPlugin(
        authentication: auth,
        cloudOrigin: Uri.parse('https://cloud.example.test'),
        carrierBuilder: (_, value) {
          bridge = value;
          return const SizedBox.expand();
        },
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
        expect(
          bridge!.snapshot['records'].toString(),
          contains('Shared answer'),
        );
        final workspacePicker = find.byKey(
          const ValueKey('desktop-cloud-computer.workspace'),
        );
        expect(workspacePicker.hitTestable(), findsOneWidget);
        expect(tester.getSize(workspacePicker).width, greaterThan(0));
        expect(
          calls,
          contains(('GET', '/leases/existing-lease/events', 'Bearer alice')),
        );

        await bridge!.request('draft', {
          'context': bridge!.context,
          'text': 'Continue from Desktop',
        });
        await bridge!.request('send', {
          'context': bridge!.context,
          'text': 'Continue from Desktop',
        });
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

final class _OtherWorkspacePlugin
    implements OpenMusePlugin, OpenMuseExplorerContributor {
  @override
  final descriptor = const OpenMusePluginDescriptor(
    id: 'test.other-workspace',
    name: 'Other workspace',
    version: '1.0.0',
    runtime: OpenMusePluginRuntime.builtIn,
    activationEvents: [],
    permissions: {},
  );

  @override
  Future<void> activate(OpenMusePluginContext context) async {}

  @override
  Future<void> deactivate() async {}

  @override
  Widget buildExplorerSection(BuildContext context) => TextButton(
    key: const ValueKey('other-workspace.open'),
    onPressed: () => OpenMuseWorkspaceRouting.maybeOf(context)!.open(
      OpenMuseWorkspacePage(
        id: 'test.other-workspace',
        title: 'Another page',
        builder: (_) => const Center(child: Text('Another workspace page')),
      ),
    ),
    child: const Text('Another page'),
  );

  @override
  Widget buildEditor(BuildContext context, OpenMuseResource resource) =>
      throw UnsupportedError('Workspace page only');

  @override
  Widget? buildPanel(BuildContext context, String panelId) => null;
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
