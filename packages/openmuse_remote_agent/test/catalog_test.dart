import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openmuse_i18n/openmuse_i18n.dart';
import 'package:openmuse_remote_agent/openmuse_remote_agent.dart';

RemoteAgentController client() => RemoteAgentController(
  endpoint: RemoteAgentEndpoint(
    Uri.https('agent.example.test'),
    ({bool forceRefresh = false}) async => 'fixture',
  ),
);

void main() {
  testWidgets(
    'Cloud confirmation displays actual rates and rejects malformed pricing',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: SizedBox())),
      );
      final context = tester.element(find.byType(Scaffold));
      const rates = {
        'inputMicropointsPerToken': 400,
        'outputMicropointsPerToken': 1600,
        'freeDailyMicropoints': 20000000,
      };
      expect(
        await approveRemoteAgentSend(context, 'QA', tokenPricing: const {}),
        isFalse,
      );
      if (!context.mounted) return;
      expect(
        await approveRemoteAgentSend(
          context,
          'QA',
          budgetMicropoints: '10000000',
          tokenPricing: rates,
        ),
        isFalse,
      );
      if (!context.mounted) return;
      final pending = approveRemoteAgentSend(
        context,
        'QA',
        tokenPricing: rates,
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('400'), findsOneWidget);
      expect(find.textContaining('1600'), findsOneWidget);
      expect(find.textContaining('20 points'), findsOneWidget);
      expect(find.textContaining('10.000000'), findsNothing);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(await pending, isFalse);
    },
  );
  final strings = OpenMuseStrings.forLocale('en');
  const workspace = {'id': 'w', 'title': 'Workspace'};
  test(
    'one in-flight catalog request, bundled tasks and scoped visibility',
    () async {
      var calls = 0;
      final gate = Completer<void>();
      await http.runWithClient(
        () async {
          final c = client();
          addTearDown(c.dispose);
          final first = c.load();
          final retry = c.load();
          gate.complete();
          await Future.wait([first, retry]);
          expect(calls, 1);
          expect(c.selectedWorkspace, 'w');
          expect(c.canCompose, isTrue);
          expect(c.tasks, isEmpty);
          expect(c.availabilityMessage(strings), isNull);
        },
        () => MockClient((r) async {
          calls++;
          expect(r.url.queryParameters['includeTasks'], 'true');
          expect(r.method, 'GET');
          await gate.future;
          return http.Response(
            jsonEncode({
              'workspaces': [workspace],
              'recipient': 'QA',
              'tasks': [
                {'id': 'hidden', 'workspaceId': 'other'},
              ],
            }),
            200,
          );
        }),
      );
    },
  );

  test(
    'access changes clear the old catalog and a successful retry restores it',
    () async {
      var denied = false;
      await http.runWithClient(
        () async {
          final c = client();
          addTearDown(c.dispose);
          await c.load();
          expect(c.canCompose, isTrue);
          denied = true;
          await c.load();
          expect(c.status, 403);
          expect(
            c.availabilityMessage(strings),
            strings.commonCloudAccessDenied(),
          );
          expect(c.canCompose, isFalse);
          expect(c.selectedWorkspace, isNull);
          expect(c.workspaces, isEmpty);
          expect(c.loading, isFalse);
          expect(
            await c.send(
              'private',
              approve: (_) async => fail('must not ask for consent'),
            ),
            isFalse,
          );
          denied = false;
          await c.load();
          expect(c.canCompose, isTrue);
          expect(c.status, isNull);
        },
        () => MockClient(
          (r) async => denied
              ? http.Response('{}', 403)
              : http.Response(
                  jsonEncode({
                    'workspaces': [workspace],
                    'recipient': 'QA',
                    'tasks': [],
                  }),
                  200,
                ),
        ),
      );
    },
  );

  test(
    'empty writable catalog and missing quote are distinct terminal states',
    () async {
      var missing = true;
      await http.runWithClient(
        () async {
          final c = client();
          addTearDown(c.dispose);
          await c.load();
          expect(
            c.availabilityMessage(strings),
            strings.commonCloudNoWritableWorkspace(),
          );
          expect(c.canCompose, isFalse);
          missing = false;
          await c.load();
          expect(
            c.availabilityMessage(strings),
            strings.commonCloudModelUnavailable(),
          );
          expect(c.canCompose, isFalse);
        },
        () => MockClient(
          (r) async => http.Response(
            jsonEncode({
              'workspaces': missing ? [] : [workspace],
              'tasks': [],
            }),
            200,
          ),
        ),
      );
    },
  );
}
