import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:openmuse_remote_agent/openmuse_remote_agent.dart';
import 'package:openmuse_remote_agent_frontend/openmuse_remote_agent_frontend.dart';

void main() {
  test(
    'native carrier uses existing cloud API and keeps consent and task identity',
    () async {
      final server = _Gateway();
      await http.runWithClient(() async {
        final controller = _controller();
        await controller.load();
        var consent = false, approvals = 0;
        final bridge = RemoteAgentFrontendBridge(
          controller: controller,
          approve: (_) async {
            approvals++;
            return consent;
          },
          openResource: (_) async {},
        );
        addTearDown(() {
          bridge.dispose();
          controller.dispose();
        });
        final context = bridge.context;
        expect(
          bridge.snapshot['records'].toString(),
          contains('Earlier answer'),
        );
        expect(
          jsonEncode(bridge.snapshot),
          isNot(contains('fixture-access-token')),
        );
        expect(jsonEncode(bridge.snapshot), isNot(contains('leaseRef')));
        expect(
          await bridge.request('send', {'context': context, 'text': 'Denied'}),
          {'accepted': false},
        );
        expect(server.prompts, isEmpty);
        expect(server.leases, 0);
        expect(controller.draft.text, 'Denied');
        consent = true;
        expect(
          await bridge.request('send', {
            'context': context,
            'text': 'Continue',
            'requestId': 'request-continue',
          }),
          {'accepted': true},
        );
        await _settle();
        expect(approvals, 2);
        expect(server.leases, 1);
        expect(server.prompts, ['Continue']);
        expect(controller.selectedTask, 'task-1');
        expect(bridge.context, context);
        expect(
          controller.transcriptEvents.toString(),
          contains('Native answer'),
        );
        expect(controller.draft.text, isEmpty);
        expect(
          controller.transcriptEvents
              .where((e) => e['clientRequestId'] == 'request-continue')
              .single['params'],
          {'text': 'Continue'},
        );
        final original = controller.transcriptEvents.first;
        expect(
          () => ((original['params'] as Map)['text'] = 'mutated'),
          throwsUnsupportedError,
        );
      }, () => _Transport(server));
    },
  );

  test(
    'old navigation and unknown operations cannot send or expose another resource',
    () async {
      final server = _Gateway();
      await http.runWithClient(() async {
        final controller = _controller();
        await controller.load();
        final bridge = RemoteAgentFrontendBridge(
          controller: controller,
          approve: (_) async => true,
          openResource: (_) async {},
        );
        addTearDown(() {
          bridge.dispose();
          controller.dispose();
        });
        final before = bridge.context;
        await controller.selectTask(controller.tasks.last);
        expect(bridge.context, isNot(before));
        await bridge.request('draft', {
          'context': before,
          'text': 'Late original draft',
        });
        expect(controller.draft.text, isEmpty);
        await controller.selectTask(controller.tasks.first);
        expect(controller.draft.text, 'Late original draft');
        for (final method in [
          'send',
          'cancel',
          'openResource',
          'downloadResource',
          'newTask',
        ]) {
          await expectLater(
            bridge.request(method, {
              'context': before,
              'text': 'stale',
              'resource': 'other',
            }),
            throwsStateError,
          );
        }
        await expectLater(
          bridge.request('rawRpc', {
            'context': bridge.context,
            'url': 'https://other.test',
          }),
          throwsStateError,
        );
        await expectLater(
          bridge.request('send', {'context': bridge.context, 'text': '   '}),
          throwsStateError,
        );
        await expectLater(
          bridge.request('openResource', {
            'context': bridge.context,
            'resource': 'other',
          }),
          throwsStateError,
        );
        expect(server.prompts, isEmpty);
        expect(server.leases, 0);
        expect(server.deletes, 0);
      }, () => _Transport(server));
    },
  );

  test(
    'allocation keeps one frontend generation and teardown never cancels accepted work',
    () async {
      final server = _Gateway()..empty = true;
      await http.runWithClient(() async {
        final controller = _controller();
        await controller.load();
        final bridge = RemoteAgentFrontendBridge(
          controller: controller,
          approve: (_) async => true,
          openResource: (_) async {},
        );
        final before = bridge.context;
        expect(
          await bridge.request('send', {'context': before, 'text': 'Start'}),
          {'accepted': true},
        );
        expect(controller.selectedTask, 'task-1');
        expect(bridge.context, before);
        expect(server.createdTasks, 1);
        expect(server.leases, 1);
        expect(server.prompts, ['Start']);
        bridge.dispose();
        controller.dispose();
        await _settle();
        expect(server.deletes, 0);
        await expectLater(
          bridge.request('send', {'context': before, 'text': 'disposed'}),
          throwsStateError,
        );
      }, () => _Transport(server));
    },
  );

  test(
    'typing during consent remains an unsent draft after admission',
    () async {
      final server = _Gateway();
      await http.runWithClient(() async {
        final controller = _controller();
        await controller.load();
        final approval = Completer<bool>();
        final bridge = RemoteAgentFrontendBridge(
          controller: controller,
          approve: (_) => approval.future,
          openResource: (_) async {},
        );
        addTearDown(() {
          bridge.dispose();
          controller.dispose();
        });
        final request = bridge.request('send', {
          'context': bridge.context,
          'text': 'First prompt',
          'requestId': 'first',
        });
        await _settle();
        expect(controller.sending, true);
        await bridge.request('draft', {
          'context': bridge.context,
          'text': 'Next native draft',
        });
        expect(server.prompts, isEmpty);
        approval.complete(true);
        expect(await request, {'accepted': true});
        expect(server.prompts, ['First prompt']);
        expect(controller.draft.text, 'Next native draft');
        await controller.selectTask(controller.tasks.last);
        await controller.selectTask(controller.tasks.first);
        expect(controller.draft.text, 'Next native draft');
      }, () => _Transport(server));
    },
  );
  testWidgets(
    'native frontend observes retained-page and application visibility',
    (tester) async {
      final server = _Gateway();
      await http.runWithClient(() async {
        final controller = _controller();
        addTearDown(controller.dispose);
        await tester.runAsync(controller.load);
        controller.draft.text = 'Keep native draft';
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        Widget view(bool visible) => MaterialApp(
          home: Scaffold(
            body: TickerMode(
              enabled: visible,
              child: Offstage(
                offstage: !visible,
                child: RemoteAgentDshConversation(
                  controller: controller,
                  carrierBuilder: (_, _) => const SizedBox.expand(),
                ),
              ),
            ),
          ),
        );
        await tester.pumpWidget(view(false));
        await tester.pumpAndSettle();
        final hidden = server.reads;
        await tester.pump(const Duration(seconds: 6));
        expect(server.reads, hidden);
        await tester.pumpWidget(view(true));
        await tester.pumpAndSettle();
        expect(server.reads, greaterThan(hidden));
        for (final state in [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
        ])
          tester.binding.handleAppLifecycleStateChanged(state);
        await tester.pumpAndSettle();
        final background = server.reads;
        await tester.pump(const Duration(seconds: 6));
        expect(server.reads, background);
        await tester.pumpWidget(view(false));
        for (final state in [
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ])
          tester.binding.handleAppLifecycleStateChanged(state);
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 6));
        expect(server.reads, background);
        await tester.pumpWidget(view(true));
        await tester.pumpAndSettle();
        expect(server.reads, greaterThan(background));
        expect(controller.draft.text, 'Keep native draft');
        expect(server.prompts, isEmpty);
        expect(server.deletes, 0);
        await tester.pumpWidget(const SizedBox.shrink());
        final disposed = server.reads;
        await tester.pump(const Duration(seconds: 6));
        expect(server.reads, disposed);
      }, () => _Transport(server));
    },
  );
}

RemoteAgentController _controller() => RemoteAgentController(
  endpoint: RemoteAgentEndpoint(
    Uri.parse('https://cloud.example.test'),
    ({bool forceRefresh = false}) async => 'fixture-access-token',
  ),
);
Future<void> _settle() async {
  for (var i = 0; i < 12; i++) await Future<void>.delayed(Duration.zero);
}

class _Gateway {
  bool empty = false;
  int leases = 0, deletes = 0, createdTasks = 0, reads = 0;
  final prompts = <String>[];
  final streams = <StreamController<List<int>>>[];
  final events = <Map<String, Object?>>[
    {
      'seq': 1,
      'method': 'user.text',
      'params': {'text': 'Previous request'},
    },
    {
      'seq': 2,
      'method': 'assistant.text',
      'params': {'text': 'Earlier answer'},
    },
    {'seq': 3, 'method': 'session.idle', 'params': <String, Object?>{}},
  ];
  Map<String, Object?> task(String id) => {
    'id': id,
    'workspaceId': 'workspace',
    'title': id,
    'active': false,
    'events': events,
    'activeLeaseRef': null,
  };
  Future<http.StreamedResponse> serve(
    http.BaseRequest request,
    List<StreamController<List<int>>> owned,
  ) async {
    expect(request.headers['Authorization'], 'Bearer fixture-access-token');
    final path = request.url.path.replaceFirst(
      '/api/openmuse/remote-agent/v1',
      '',
    );
    http.StreamedResponse json(Object value, [int status = 200]) =>
        http.StreamedResponse(
          Stream.value(utf8.encode(jsonEncode(value))),
          status,
        );
    if (path == '/workspaces')
      return json({
        'recipient': 'Fixture provider',
        'workspaces': [
          {'id': 'workspace', 'title': 'Cloud workspace'},
        ],
      });
    if (path == '/tasks' && request.method == 'GET')
      return json({
        'tasks': empty ? [] : [task('task-1'), task('task-2')],
      });
    if (path == '/tasks' && request.method == 'POST') {
      createdTasks++;
      empty = false;
      return json(task('task-1'), 201);
    }
    if (path.startsWith('/tasks/')) {
      reads++;
      return json(task(path.split('/').last));
    }
    if (path == '/leases') {
      leases++;
      return json({'leaseRef': 'fixture-lease'}, 201);
    }
    if (request.method == 'DELETE') {
      deletes++;
      return json({'state': 'released'});
    }
    if (path.endsWith('/events')) {
      final stream = StreamController<List<int>>();
      owned.add(stream);
      streams.add(stream);
      final after = int.parse(request.url.queryParameters['after'] ?? '0');
      for (final event in events.where((e) => (e['seq'] as int) > after))
        stream.add(utf8.encode('data: ${jsonEncode(event)}\n\n'));
      return http.StreamedResponse(stream.stream, 200);
    }
    if (path.endsWith('/prompt')) {
      final text = jsonDecode((request as http.Request).body)['text'] as String;
      prompts.add(text);
      final next = [
        {
          'seq': events.length + 1,
          'method': 'user.text',
          'params': {'text': text},
        },
        {
          'seq': events.length + 2,
          'method': 'assistant.text',
          'params': {'text': 'Native answer'},
        },
        {
          'seq': events.length + 3,
          'method': 'session.idle',
          'params': <String, Object?>{},
        },
      ];
      events.addAll(next);
      for (final stream in streams.where((s) => !s.isClosed))
        for (final event in next)
          stream.add(utf8.encode('data: ${jsonEncode(event)}\n\n'));
      return json({'state': 'accepted'}, 202);
    }
    throw StateError('Unexpected fixture route ${request.method} $path');
  }
}

class _Transport extends http.BaseClient {
  _Transport(this.gateway);
  final _Gateway gateway;
  final streams = <StreamController<List<int>>>[];
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      gateway.serve(request, streams);
  @override
  void close() {
    for (final stream in streams)
      if (!stream.isClosed) unawaited(stream.close());
  }
}
