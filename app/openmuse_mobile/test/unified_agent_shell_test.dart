import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:muse_dsh_conversation_flutter/muse_dsh_conversation_flutter.dart';
import 'package:openmuse_remote_agent/openmuse_remote_agent.dart';
import 'package:openmuse_mobile/workbuddy/workbuddy_shell.dart';
import 'package:openmuse_mobile/workbuddy/workbuddy_controller.dart';
import 'package:openmuse_mobile/workbuddy/workbuddy_models.dart';
import 'support/localized_test_app.dart';

void main() {
  testWidgets(
    'Cloud uses Host sidebar/composer and location/task drafts restore without cancellation',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final calls = <String>[], c = WorkBuddyController();
      c.upsertDevice(
        const WbDevice(
          id: 'paired.desktop',
          name: 'Desktop A',
          kind: WbDeviceKind.local,
        ),
      );
      c.replacePairedCatalog(
        deviceId: 'paired.desktop',
        workspaces: [
          const WbWorkspace(
            id: 'desktop-workspace',
            name: 'Local',
            deviceId: 'paired.desktop',
          ),
        ],
        sessions: [],
      );
      c.selectDevice('paired.desktop');
      http.Client client() => MockClient((request) async {
        final path = request.url.path.replaceFirst(
          '/api/openmuse/remote-agent/v1',
          '',
        );
        calls.add('${request.method} $path');
        final tasks = [
          for (var i = 1; i <= 2; i++)
            {
              'id': 't$i',
              'workspaceId': 'w1',
              'title': i == 2 ? '' : 'Cloud task $i',
              'updated': i,
              'active': false,
            },
        ];
        Object data;
        if (path == '/workspaces') {
          data = {
            'workspaces': [
              {'id': 'w1', 'title': 'My Workspace'},
            ],
            'recipient': 'QA model',
          };
        } else if (path == '/tasks') {
          data = {'tasks': tasks};
        } else if (path.startsWith('/tasks/')) {
          data = {
            ...tasks.firstWhere((t) => t['id'] == path.split('/').last),
            'activeLeaseRef': null,
            'events': [
              {
                'seq': 1,
                'method': 'assistant.text',
                'params': {'text': 'Stored Cloud answer'},
              },
            ],
          };
        } else {
          throw StateError('Unexpected $path');
        }
        return http.Response(jsonEncode(data), 200);
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(
          localizedTestApp(
            home: WorkBuddyShell(
              controller: c,
              remoteAgentEndpoint: RemoteAgentEndpoint(
                Uri.parse('https://cloud.test'),
                ({bool forceRefresh = false}) async => 'qa-token',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('wb-composer')),
          'desktop draft',
        );
        c.selectDevice(kCloudDeviceId);
        await tester.pumpAndSettle();
        expect(find.byType(DshConversationSurface), findsOneWidget);
        expect(find.byKey(const ValueKey('wb-composer')), findsOneWidget);
        expect(find.byKey(const ValueKey('remote-agent-prompt')), findsNothing);
        expect(c.openTaskId, 'cloud.task.t1');
        await tester.enterText(
          find.byKey(const ValueKey('wb-composer')),
          'cloud first task draft',
        );
        await tester.pumpAndSettle();
        // Cloud exposes its configured recipient; opening Desktop's model
        // editor here would mutate a different execution location.
        expect(
          tester
              .widget<TextButton>(find.byKey(const ValueKey('wb-model')))
              .onPressed,
          isNull,
        );
        c.openTaskById('cloud.task.t2');
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('wb-composer')),
          'cloud second task draft',
        );
        c.openTaskById('cloud.task.t1');
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<TextField>(find.byKey(const ValueKey('wb-composer')))
              .controller!
              .text,
          'cloud first task draft',
        );
        c.toggleDrawer();
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('wb-drawer-device')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('wb-device-select-paired.desktop')),
        );
        await tester.pumpAndSettle();
        expect(c.selectedDeviceId, 'paired.desktop');
        c.closeDrawer();
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<TextField>(find.byKey(const ValueKey('wb-composer')))
              .controller!
              .text,
          'desktop draft',
        );
        c.selectDevice(kCloudDeviceId);
        await tester.pumpAndSettle();
        expect(c.openTaskId, 'cloud.task.t1');
        expect(
          tester
              .widget<TextField>(find.byKey(const ValueKey('wb-composer')))
              .controller!
              .text,
          'cloud first task draft',
        );
        c.toggleDrawer();
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('wb-drawer-device')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('wb-recent-task-cloud.task.t1')),
          findsOneWidget,
        );
        final cloudDevice = c.devices.firstWhere((d) => d.id == kCloudDeviceId);
        expect(find.text('${cloudDevice.name} · My Workspace'), findsNothing);
        expect(
          find.byKey(const ValueKey('wb-recent-task-cloud.task.t2')),
          findsNothing,
        );
        expect(
          tester
              .getSize(
                find.byKey(const ValueKey('wb-recent-task-cloud.task.t1')),
              )
              .height,
          46,
        );
        expect(
          calls.any((x) => x.startsWith('DELETE') || x.startsWith('POST')),
          false,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        c.dispose();
      }, client);
    },
  );
}
