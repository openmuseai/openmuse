@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:muse_dsh_conversation_protocol/muse_dsh_conversation_protocol.dart';
import 'package:openmuse_web/workbench/native_conversation.dart';

void main() {
  testWidgets(
    'Desktop consent reaches core; decline and navigation never send',
    (tester) async {
      final requests = <String>[], transport = _DesktopTransport(requests);
      final c = WebNativeConversation(
        DshNativeGatewayClient(
          origin: Uri.parse('https://desktop.example.test'),
          bootstrapPath: '',
          pathPrefix: '/openmuse/dsh',
          client: transport,
        ),
      );
      await c.load();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: WebDesktopConversationView(
              controller: c,
              fallback: const SizedBox.shrink(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> compose(String value) async {
        await tester.enterText(
          find.byKey(const ValueKey('dsh-native.composer')),
          value,
        );
        await tester.tap(find.byKey(const ValueKey('dsh-native.send')));
        await tester.pumpAndSettle();
      }

      await compose('declined draft');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(requests.where((r) => r.endsWith('/session/prompt')), isEmpty);
      expect(c.draft.text, 'declined draft');
      await compose('authorized draft');
      await tester.tap(find.byKey(const ValueKey('ai-sharing-allow')));
      await tester.pumpAndSettle();
      expect(
        requests.where((r) => r.endsWith('/session/prompt')),
        hasLength(1),
      );
      expect(c.draft.text, isEmpty);
      await compose('revoked draft');
      c.activate(false);
      await tester.tap(find.byKey(const ValueKey('ai-sharing-allow')));
      await tester.pumpAndSettle();
      expect(
        requests.where((r) => r.endsWith('/session/prompt')),
        hasLength(1),
      );
      expect(c.draft.text, 'revoked draft');
      expect(requests.any((r) => r.contains('/cancel')), false);
      await tester.pumpWidget(const SizedBox.shrink());
      c.dispose();
      await tester.pump(const Duration(seconds: 3));
    },
  );

  test(
    'Browser Desktop native adapter retains independent task drafts and does not cancel on selection',
    () async {
      final requests = <String>[], transport = _DesktopTransport(requests);
      final c = WebNativeConversation(
        DshNativeGatewayClient(
          origin: Uri.parse('https://desktop.example.test'),
          bootstrapPath: '',
          pathPrefix: '/openmuse/dsh',
          client: transport,
        ),
      );
      await c.load();
      expect(c.failure, isNull);
      expect(c.workspace, 'w1');
      expect(c.session, 's1');
      c.draft.text = 'Desktop first draft';
      await c.select('w2', 's2');
      c.draft.text = 'Desktop second draft';
      await c.select('w1', 's1');
      expect(c.draft.text, 'Desktop first draft');
      await c.select('w2', 's2');
      expect(c.draft.text, 'Desktop second draft');
      c.activate(false);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      c.activate(true);
      expect(
        requests.any((r) => r.contains('/cancel') || r.contains('/prompt')),
        false,
      );
      expect(
        requests.every((r) => r.contains('/openmuse/dsh/openmuse-native/')),
        true,
      );
      await c.select('w2', null);
      c.draft.text = 'Unsent new-task draft';
      final remembered = c.savedDrafts;
      final restored = WebNativeConversation(
        DshNativeGatewayClient(
          origin: Uri.parse('https://desktop.example.test'),
          bootstrapPath: '',
          pathPrefix: '/openmuse/dsh',
          client: _DesktopTransport([]),
        ),
        initialWorkspace: 'w2',
        initialDrafts: remembered,
        initialSessions: c.savedSessions,
      );
      await restored.load();
      expect(restored.workspace, 'w2');
      expect(restored.session, isNull);
      expect(restored.draft.text, 'Unsent new-task draft');
      await restored.select('w1', 's1');
      expect(restored.draft.text, 'Desktop first draft');
      restored.dispose();
      c.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 10));
    },
  );
}

final class _DesktopTransport extends http.BaseClient {
  _DesktopTransport(this.requests);
  final List<String> requests;
  final streams = <StreamController<List<int>>>[];
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add('${request.method} ${request.url.path}');
    final path = request.url.path.replaceFirst(
      '/openmuse/dsh/openmuse-native/v1',
      '',
    );
    Object response;
    final now = DateTime.now().toUtc().toIso8601String();
    if (path == '/hello') {
      response = {
        'protocolVersion': 1,
        'dshVersion': '0.2.0-rc.2',
        'capabilities': [],
        'compatibility': {
          'nativeConversationCompatible': true,
          'fallbackRequired': false,
          'unsupportedPlugins': [],
        },
      };
    } else if (path == '/workspaces') {
      response = {
        'items': [
          for (var i = 1; i <= 2; i++)
            {
              'workspaceId': 'w$i',
              'title': 'Workspace $i',
              'sessionIds': ['s$i'],
              'createdAt': now,
              'updatedAt': now,
            },
        ],
      };
    } else if (path == '/sessions') {
      response = {
        'items': [
          for (var i = 1; i <= 2; i++)
            {
              'sessionId': 's$i',
              'updatedAt': 1,
              'running': false,
              'blank': false,
              'projections': {
                'asOfSeq': 0,
                'values': {'title': 'Task $i'},
              },
            },
        ],
      };
    } else if (path == '/negotiate') {
      response = {
        'schemaVersion': 1,
        'mode': 'native',
        'contributions': [],
        'plugins': [],
      };
    } else if (path == '/session/options') {
      response = {
        'models': {
          'default': {'provider': 'qa', 'model': 'm1'},
          'groups': [
            {
              'id': 'qa',
              'name': 'QA',
              'models': [
                {'id': 'm1', 'name': 'Model'},
              ],
            },
          ],
        },
        'permissions': {'defaultPreset': 'workspace', 'options': []},
      };
    } else if (path == '/session/prompt') {
      response = {'accepted': true};
    } else if (path == '/session/page') {
      response = {'records': [], 'hasMore': false};
    } else if (path == '/session/follow') {
      final stream = StreamController<List<int>>();
      streams.add(stream);
      stream.add(
        utf8.encode(
          'event: frame\ndata: ${jsonEncode({
            'type': 'snapshot',
            'header': {'id': request.url.queryParameters['sessionId']},
            'cursor': 0,
            'records': [],
            'hasMore': false,
            'projections': {'values': {}},
          })}\n\n',
        ),
      );
      return http.StreamedResponse(stream.stream, 200);
    } else {
      throw StateError('Unexpected ${request.method} $path');
    }
    return http.StreamedResponse(
      Stream.value(utf8.encode(jsonEncode(response))),
      200,
    );
  }

  @override
  void close() {
    for (final s in streams) {
      if (!s.isClosed) unawaited(s.close());
    }
  }
}
