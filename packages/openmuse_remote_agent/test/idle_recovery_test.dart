import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:muse_dsh_conversation_protocol/muse_dsh_conversation_protocol.dart'
    show TurnBatch, TurnSource;
import 'package:openmuse_remote_agent/openmuse_remote_agent.dart';

RemoteAgentController controller({
  bool inline = false,
  RejectedPromptStore? storage,
}) => RemoteAgentController(
  inlineReplies: inline,
  rejectedPrompts: storage,
  endpoint: RemoteAgentEndpoint(
    Uri.parse('https://agent.example.test'),
    ({bool forceRefresh = false}) async => 'qa-token',
  ),
);
Future<void> settle() async {
  for (var i = 0; i < 12; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

class _Rejected implements RejectedPromptStore {
  final data = <(String, String), RejectedPrompt>{};
  @override
  Future<RejectedPrompt?> read(String workspace, String task) async =>
      data[(workspace, task)];
  @override
  Future<void> write(
    String workspace,
    String task,
    RejectedPrompt? value,
  ) async {
    if (value == null) {
      data.remove((workspace, task));
    } else {
      data[(workspace, task)] = value;
    }
  }
}

void main() {
  test(
    'cloud turn uploads binary once to its approved lease before the prompt',
    () async {
      final server = _Server()..retired = true;
      await http.runWithClient(() async {
        final c = controller(inline: true);
        addTearDown(c.dispose);
        await c.load();
        final batch = TurnBatch([
          TurnSource('txt', 4, () => Stream.value([0, 255, 128, 1])),
        ], () => true);
        expect(
          await c.send('inspect', inputs: batch, approve: (_) async => true),
          isTrue,
        );
        expect(server.batch, batch.id);
        expect(server.upload, [0, 255, 128, 1]);
        expect(server.delivered, ['inspect']);
        expect(server.promptCount, 1);
      }, server.client);
    },
  );

  test(
    'reopen a rejected turn for manual editing without allocating or sending',
    () async {
      final server = _Server()
        ..retired = true
        ..rejectLease = 402;
      final storage = _Rejected();
      await http.runWithClient(() async {
        final a = controller(inline: true, storage: storage);
        await a.load();
        expect(await a.send('draft', approve: (_) async => true), false);
        a.dispose();
        final attempts = server.createdLeases;
        final b = controller(inline: true, storage: storage);
        addTearDown(b.dispose);
        await b.load();
        expect(b.status, 402);
        expect(b.store.snapshot.rows.last.text, 'draft');
        expect(b.draft.text, isEmpty);
        expect(server.createdLeases, attempts);
        expect(server.promptCount, 0);
        await b.selectTask(null);
        expect(b.hasInlineFailure, false);
        await b.selectTask(b.tasks.first);
        expect(b.status, 402);
        server.rejectLease = null;
        expect(await b.send('edited', approve: (_) async => true), true);
        expect(storage.data, isEmpty);
        expect(server.delivered, ['edited']);
      }, server.client);
    },
  );

  test('journal confirmation supersedes a stale rejection', () async {
    final server = _Server()
      ..retired = true
      ..externalCompleted = true;
    final storage = _Rejected();
    await storage.write('workspace-1', 'task-1', (
      cursor: 3,
      text: 'A prompt from another device',
    ));
    await http.runWithClient(() async {
      final c = controller(inline: true, storage: storage);
      addTearDown(c.dispose);
      await c.load();
      expect(c.hasInlineFailure, false);
      expect(storage.data, isEmpty);
      expect(server.promptCount, 0);
    }, server.client);
  });

  for (final committed in [true, false]) {
    test(
      '408 checks matching journal, never repeats POST (committed=$committed)',
      () async {
        final server = _Server(expireOnWatch: false)
          ..retired = true
          ..pauseEvents = true
          ..lostAck = true
          ..committed = committed;
        await http.runWithClient(() async {
          final c = controller(inline: true);
          await c.load();
          final before = server.taskReads;
          expect(await c.send('test', approve: (_) async => true), committed);
          expect(server.promptCount, 1);
          expect(server.taskReads, greaterThanOrEqualTo(before + 2));
          expect(server.delivered, committed ? ['test'] : isEmpty);
          expect(c.hasInlineFailure, !committed);
          c.dispose();
        }, server.client);
      },
    );
  }
  for (final state in ['retired', 'replaced', 'running']) {
    test(
      '409 waits for journalled closure before allocating (old task $state)',
      () async {
        final server = _Server(expireOnWatch: false)..handoff = state;
        await http.runWithClient(() async {
          final c = controller(inline: true);
          await c.load();
          await c.selectTask(null);
          final canAllocate = state == 'retired';
          expect(await c.send('new', approve: (_) async => true), canAllocate);
          expect(server.attempts, canAllocate ? 2 : 1);
          expect(server.delivered, canAllocate ? ['new'] : isEmpty);
          expect(server.handoffReads, canAllocate ? 3 : 1);
          expect(server.deletedLeases, 0);
          c.dispose();
        }, server.client);
      },
    );
  }

  test(
    'idle retirement keeps the view, selection and composing range',
    () async {
      final server = _Server(expireOnWatch: false)
        ..pauseEvents = true
        ..externalLease = true;
      await http.runWithClient(() async {
        final c = controller(inline: true);
        await c.load();
        await server.replacementSubscribed.future;
        final view = c.viewContext;
        final draft = TextEditingValue(
          text: 'x' * 6500,
          selection: const TextSelection.collapsed(offset: 4100),
          composing: const TextRange(start: 4099, end: 4101),
        );
        c.draft.value = draft;
        server.pausedStream!.add(
          utf8.encode(
            'data: {"seq":5,"method":"lease.closed","params":{}}\n\n',
          ),
        );
        await settle();
        expect(c.runtimeRetired, true);
        expect(c.viewContext, view);
        expect(c.draft.value, draft);
        c.dispose();
      }, server.client);
    },
  );

  testWidgets('an occupied account explains why a new task must wait', (
    tester,
  ) async {
    final server = _Server()
      ..retired = true
      ..rejectLease = 409;
    await http.runWithClient(() async {
      final c = controller(inline: true);
      await tester.runAsync(() async {
        await c.load();
        await settle();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: RemoteAgentConversation(controller: c)),
        ),
      );
      final submitted = c.send('test', approve: (_) async => true);
      await tester.pump();
      expect(await submitted, false);
      await tester.pump();
      expect(find.textContaining('previous task'), findsOneWidget);
      expect(server.delivered, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      c.dispose();
      await tester.pump();
    }, server.client);
  });

  testWidgets('inline activity follows the journal and yields to the answer', (
    tester,
  ) async {
    final server = _Server()
      ..retired = true
      ..pauseEvents = true;
    await http.runWithClient(() async {
      final c = controller(inline: true);

      await tester.runAsync(() async {
        await c.load();
        await settle();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: RemoteAgentConversation(controller: c)),
        ),
      );
      final gate = Completer<bool>();
      final submitted = c.send('test', approve: (_) => gate.future);
      await tester.pump();
      expect(find.text('Waiting'), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (w) => w is RotationTransition && w.child is CustomPaint,
        ),
        findsOneWidget,
      );
      gate.complete(true);
      await tester.pump();
      expect(await submitted, true, reason: 'status=${c.status}');
      await tester.pump();
      expect(find.text('Thinking'), findsOneWidget);
      void event(int seq, String method, Map<String, Object> params) {
        final frame = {'seq': seq, 'method': method, 'params': params};
        server.pausedStream!.add(utf8.encode('data: ${jsonEncode(frame)}\n\n'));
      }

      event(4, 'user.text', {'text': 'test'});
      event(5, 'tool.call', {'callId': 'c1', 'name': 'read', 'text': '{}'});
      await tester.pump();
      await tester.pump();
      expect(find.text('Working'), findsOneWidget);
      await tester.tap(find.text('Working'));
      event(6, 'tool.result', {'callId': 'c1', 'text': 'ok'});
      event(7, 'assistant.text', {'text': 'Answer'});
      event(8, 'session.idle', {});
      await tester.pumpAndSettle();
      expect(find.text('Working'), findsNothing);
      expect(find.text('Thinking'), findsNothing);
      expect(
        find.byWidgetPredicate(
          (w) => w is RotationTransition && w.child is CustomPaint,
        ),
        findsNothing,
      );
      expect(c.store.snapshot.rows.last.text, 'Answer');
      await tester.pumpWidget(const SizedBox.shrink());
      c.dispose();
      await tester.pump();
    }, server.client);
  });

  test(
    'local echo precedes consent, cancellation and duplicate taps do not send',
    () async {
      final server = _Server()..retired = true;
      await http.runWithClient(() async {
        final c = controller(inline: true);
        addTearDown(c.dispose);
        await c.load();
        final gate = Completer<bool>();
        final send = c.send('你好', approve: (_) => gate.future);
        expect(c.store.snapshot.rows.last.text, '你好');
        expect(c.transcriptEvents.last['method'], 'lease.closed');
        expect(c.draft.text, isEmpty);
        expect(await c.send('again', approve: (_) async => true), false);
        gate.complete(false);
        expect(await send, false);
        expect(c.store.snapshot.rows.map((r) => r.text), isNot(contains('你好')));
        expect(server.delivered, isEmpty);
        expect(c.hasInlineFailure, false);
      }, server.client);
    },
  );
  test(
    'insufficient credits preserve one local question without changing history',
    () async {
      final server = _Server()
        ..retired = true
        ..rejectLease = 402;
      await http.runWithClient(() async {
        final c = controller(inline: true);
        addTearDown(c.dispose);
        await c.load();
        expect(await c.send('test', approve: (_) async => true), false);
        expect(c.hasInlineFailure, true);
        expect(c.status, 402);
        expect(c.store.snapshot.rows.last.text, 'test');
        expect(server.delivered, isEmpty);
        await c.selectTask(null);
        expect(c.hasInlineFailure, false);
        expect(c.store.snapshot.rows, isEmpty);
      }, server.client);
    },
  );
  test(
    'SSE replaces the echo exactly once and never clears a subsequent draft',
    () async {
      final server = _Server()
        ..retired = true
        ..pauseEvents = true;
      await http.runWithClient(() async {
        final c = controller(inline: true);
        addTearDown(c.dispose);
        await c.load();
        expect(await c.send('test', approve: (_) async => true), true);
        await settle();
        c.draft.text = 'next';
        for (final frame in [
          {
            'seq': 4,
            'method': 'user.text',
            'params': {'text': 'test'},
          },
          {
            'seq': 4,
            'method': 'user.text',
            'params': {'text': 'test'},
          },
          {
            'seq': 5,
            'method': 'assistant.text',
            'params': {'text': 'OK'},
          },
          {'seq': 6, 'method': 'session.idle', 'params': {}},
        ]) {
          server.pausedStream!.add(
            utf8.encode('data: ${jsonEncode(frame)}\n\n'),
          );
        }
        await settle();
        expect(c.running, false);
        expect(c.draft.text, 'next');
        expect(
          c.store.snapshot.rows.where((r) => r.text == 'test'),
          hasLength(1),
        );
        expect(c.store.snapshot.rows.last.text, 'OK');
        expect(server.delivered, ['test']);
      }, server.client);
    },
  );

  test(
    'an accepted prompt does not wait for or inherit sidebar failure',
    () async {
      final server = _Server(expireOnWatch: false);
      await http.runWithClient(() async {
        final c = controller();
        await c.load();
        server.sidebarGate = Completer<void>();
        final sent = c.send('One prompt', approve: (_) async => true);
        await settle();
        expect(c.sending, isFalse);
        expect(await sent, true);
        server.sidebarGate!.completeError(StateError('list unavailable'));
        await settle();
        expect(c.status, isNull);
        expect(server.delivered, ['One prompt']);
        c.dispose();
      }, server.client);
    },
  );

  for (final replaced in [false, true]) {
    test(
      'stalled event stream reconciles only the active lease, replaced=$replaced',
      () async {
        final server = _Server(expireOnWatch: false)..pauseEvents = true;
        await http.runWithClient(() async {
          final c = controller();
          await c.load();
          expect(await c.send('One prompt', approve: (_) async => true), true);
          await settle();
          expect(c.running, isTrue);
          expect(server.pausedStream, isNotNull);
          final before = server.taskReads;
          if (replaced) server.detailLease = 'other';
          await Future<void>.delayed(const Duration(milliseconds: 250));
          expect(server.taskReads, before);
          await Future<void>.delayed(const Duration(seconds: 3));
          expect(server.taskReads, before + 1);
          expect(c.running, replaced);
          final reply = {
            'seq': 5,
            'method': 'assistant.text',
            'params': {'text': 'From task journal'},
          };
          if (!replaced) {
            server.pausedStream!.add(
              utf8.encode('data: ${jsonEncode(reply)}\n\n'),
            );
            await settle();
          }
          expect(
            c.transcriptEvents.where((e) => e['seq'] == 5).length,
            replaced ? 0 : 1,
          );
          expect(server.delivered, ['One prompt']);
          c.dispose();
        }, server.client);
      },
    );
  }

  testWidgets('task polling follows both page and app visibility', (
    tester,
  ) async {
    final server = _Server()..retired = true;
    await http.runWithClient(() async {
      final c = controller();
      addTearDown(c.dispose);
      await tester.runAsync(() async {
        await c.load();
        await settle();
      });
      c.draft.text = 'Unsent task draft';
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      Widget view(bool visible) => MaterialApp(
        home: Scaffold(
          body: TickerMode(
            enabled: visible,
            child: Offstage(
              offstage: !visible,
              child: RemoteAgentConversation(controller: c),
            ),
          ),
        ),
      );

      await tester.pumpWidget(view(false));
      await tester.pumpAndSettle();
      final initiallyHiddenReads = server.taskReads;
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(server.taskReads, initiallyHiddenReads);

      await tester.pumpWidget(view(true));
      await tester.pumpAndSettle();
      expect(server.taskReads, greaterThan(initiallyHiddenReads));
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pumpAndSettle();
      final backgroundReads = server.taskReads;
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(server.taskReads, backgroundReads);

      await tester.pumpWidget(view(false));
      for (final state in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pumpAndSettle();
      final resumedHiddenReads = server.taskReads;
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(server.taskReads, resumedHiddenReads);

      server.externalCompleted = true;
      await tester.pumpWidget(view(true));
      await tester.pumpAndSettle();
      expect(server.taskReads, greaterThan(resumedHiddenReads));
      expect(
        c.store.snapshot.rows.map((row) => row.text),
        containsAllInOrder(['Earlier reply', 'Completed elsewhere']),
      );
      expect(c.draft.text, 'Unsent task draft');
      expect(server.createdLeases, 0);
      expect(server.delivered, isEmpty);

      await tester.pumpWidget(const SizedBox.shrink());
      final disposedViewReads = server.taskReads;
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(server.taskReads, disposedViewReads);
    }, server.client);
  });

  test(
    'initial catalog loading does not enable sending or overwrite an early draft',
    () async {
      final gate = Completer<void>(), server = _Server(workspaceGate: gate);
      await http.runWithClient(() async {
        final c = controller();
        c.draft.text = 'early unsent draft';
        final load = c.load();
        await settle();
        expect(c.loading, true);
        expect(c.store.snapshot.phase.toString(), isNot(contains('live')));
        expect(
          await c.send(
            'must not send while loading',
            approve: (_) async => true,
          ),
          false,
        );
        expect(server.createdLeases, 0);
        expect(c.draft.text, 'early unsent draft');
        gate.complete();
        await load;
        await settle();
        c.dispose();
      }, server.client);
    },
  );
  test(
    'task history selection disables sends until the selected context is loaded',
    () async {
      final server = _Server();
      await http.runWithClient(() async {
        final c = controller();
        await c.load();
        await settle();
        server.taskGate = Completer<void>();
        final selection = c.selectTask(server.task);
        await settle();
        expect(c.loading, true);
        expect(
          await c.send('wrong context', approve: (_) async => true),
          false,
        );
        expect(server.delivered, isEmpty);
        server.taskGate!.complete();
        await selection;
        expect(c.loading, false);
        c.dispose();
      }, server.client);
    },
  );
  test(
    'expired runtime retains DSH history and renews the same task after consent',
    () async {
      final server = _Server();
      await http.runWithClient(() async {
        final c = controller();
        await c.load();
        await settle();
        expect(c.runtimeRetired, true);
        expect(
          c.store.snapshot.rows.any((r) => r.text == 'Earlier reply'),
          true,
        );
        final approval = Completer<bool>();
        final sent = c.send(
          'Continue this task',
          approve: (_) => approval.future,
        );
        await settle();
        expect(server.createdLeases, 0);
        approval.complete(true);
        expect(await sent, true);
        await settle();
        expect(server.createdLeases, 1);
        expect(server.createdTasks, 0);
        expect(server.delivered, ['Continue this task']);
        expect(
          c.store.snapshot.rows.any((r) => r.text == 'Earlier reply'),
          true,
        );
        expect(
          c.store.snapshot.rows.any((r) => r.text == 'Continued reply'),
          true,
        );
        c.dispose();
      }, server.client);
    },
  );
  test(
    'send racing idle expiry retries only the rejected prompt once',
    () async {
      final server = _Server(expireOnWatch: false);
      await http.runWithClient(() async {
        final c = controller();
        await c.load();
        expect(
          await c.send('Continue this task', approve: (_) async => true),
          true,
        );
        await settle();
        expect(server.rejectedPrompts, 1);
        expect(server.createdLeases, 1);
        expect(server.delivered, ['Continue this task']);
        c.dispose();
      }, server.client);
    },
  );
  test('inaccessible task does not authorize expiry renewal', () async {
    final server = _Server(denyTaskAfterExpiry: true);
    await http.runWithClient(() async {
      final c = controller();
      await c.load();
      await settle();
      expect(c.status, 410);
      expect(server.createdLeases, 0);
      expect(server.delivered, isEmpty);
      c.dispose();
    }, server.client);
  });
  for (final accepted in [true, false]) {
    test(
      'renewal respects scoped server consent, accepted=$accepted',
      () async {
        final server = _Server()
          ..quote = {'accepted': accepted, 'consentScope': 'current'};
        await http.runWithClient(() async {
          final c = controller();
          await c.load();
          await settle();
          var prompts = 0;
          expect(
            await c.send(
              'Continue',
              approve: (_) async {
                prompts++;
                return true;
              },
            ),
            true,
          );
          expect(prompts, accepted ? 0 : 1);
          expect(server.approval, server.quote);
          expect(server.delivered, ['Continue']);
          c.dispose();
        }, server.client);
      },
    );
  }

  test('revoked consent blocks silent retry and refreshes approval', () async {
    final server = _Server()
      ..quote = {'accepted': true, 'consentScope': 'old'}
      ..revoke = true;
    await http.runWithClient(() async {
      final c = controller();
      await c.load();
      await settle();
      var prompts = 0;
      Future<bool> decline(String _) async {
        prompts++;
        return false;
      }

      expect(await c.send('Keep draft', approve: decline), false);
      expect(prompts, 0);
      expect(await c.send('Keep draft', approve: decline), false);
      expect(prompts, 1);
      expect(server.delivered, isEmpty);
      c.dispose();
    }, server.client);
  });

  test('declined consent preserves draft and sends nothing', () async {
    final server = _Server();
    await http.runWithClient(() async {
      final c = controller();
      await c.load();
      await settle();
      expect(await c.send('Keep my draft', approve: (_) async => false), false);
      expect(c.draft.text, 'Keep my draft');
      expect(server.createdLeases, 0);
      expect(server.delivered, isEmpty);
      c.dispose();
    }, server.client);
  });
  test(
    'location change revokes a pending consent before allocating or sending',
    () async {
      final server = _Server();
      await http.runWithClient(() async {
        final c = controller();
        await c.load();
        await settle();
        final approved = Completer<bool>();
        final sent = c.send('Scoped draft', approve: (_) => approved.future);
        await settle();
        c.revokePendingSend();
        approved.complete(true);
        expect(await sent, false);
        expect(c.draft.text, 'Scoped draft');
        expect(server.createdLeases, 0);
        expect(server.delivered, isEmpty);
        c.dispose();
      }, server.client);
    },
  );
  test('repeated expiry is bounded rather than looping renewals', () async {
    final server = _Server(expireOnWatch: false, rejectReplacement: true);
    await http.runWithClient(() async {
      final c = controller();
      await c.load();
      expect(
        await c.send('Continue this task', approve: (_) async => true),
        false,
      );
      expect(server.createdLeases, 1);
      expect(server.rejectedPrompts, 2);
      expect(server.delivered, isEmpty);
      c.dispose();
    }, server.client);
  });
  test(
    'leaving a task or disposing its view never deletes accepted server work',
    () async {
      final server = _Server(expireOnWatch: false);
      await http.runWithClient(() async {
        final c = controller();
        await c.load();
        c.draft.text = 'Saved task draft';
        await c.selectTask(null);
        expect(server.deletedLeases, 0);
        await c.selectTask(server.task.cast<String, dynamic>());
        expect(c.draft.text, 'Saved task draft');
        c.dispose();
        await settle();
        expect(server.deletedLeases, 0);
      }, server.client);
    },
  );

  test(
    'an open task follows the replacement lease from another device',
    () async {
      final server = _Server();
      await http.runWithClient(() async {
        final c = controller();
        addTearDown(c.dispose);
        c.setTaskViewVisible(true);
        await c.load();
        await settle();
        expect(c.runtimeRetired, true);

        c.draft.text = 'Unsent draft on this device';
        server.externalLease = true;
        await server.replacementSubscribed.future.timeout(
          const Duration(seconds: 8),
        );
        await settle();
        expect(c.selectedTask, 'task-1');
        expect(c.runtimeRetired, false);
        expect(server.replacementWatchCursor, '4');
        expect(
          c.store.snapshot.rows.map((row) => row.text),
          containsAllInOrder(['Earlier reply', 'Continued reply']),
        );
        expect(c.draft.text, 'Unsent draft on this device');
        expect(server.createdLeases, 0);
        expect(server.delivered, isEmpty);
      }, server.client);
    },
  );

  test('hidden views catch up completed turns when shown again', () async {
    final server = _Server()..retired = true;
    await http.runWithClient(() async {
      final c = controller();
      addTearDown(c.dispose);
      await c.load();
      c.setTaskViewVisible(true);
      await settle();
      c.setTaskViewVisible(false);
      final readsBeforeHiding = server.taskReads;
      server.externalCompleted = true;
      await Future<void>.delayed(const Duration(seconds: 5));
      expect(server.taskReads, readsBeforeHiding);

      c.setTaskViewVisible(true);
      await settle();
      expect(c.selectedTask, 'task-1');
      expect(
        c.store.snapshot.rows.map((row) => row.text),
        containsAllInOrder(['Earlier reply', 'Completed elsewhere']),
      );
      await c.selectTask(null);
      final readsAfterLeaving = server.taskReads;
      await settle();
      expect(server.taskReads, readsAfterLeaving);
      expect(server.deletedLeases, 0);
    }, server.client);
  });
}

class _Server {
  String? batch;
  final upload = <int>[];
  _Server({
    this.workspaceGate,
    this.expireOnWatch = true,
    this.denyTaskAfterExpiry = false,
    this.rejectReplacement = false,
  });
  final Completer<void>? workspaceGate;
  Completer<void>? taskGate, sidebarGate;
  Map<String, dynamic>? quote, approval;
  int? rejectLease;
  bool revoke = false;
  bool pauseEvents = false;
  String? detailLease;
  StreamController<List<int>>? pausedStream;
  final bool expireOnWatch, denyTaskAfterExpiry, rejectReplacement;
  bool retired = false;
  bool externalLease = false, externalCompleted = false;
  final replacementSubscribed = Completer<void>();
  String? replacementWatchCursor;
  String? handoff;
  int handoffReads = 0;
  bool lostAck = false, committed = false;
  int promptCount = 0, attempts = 0;
  int taskReads = 0;
  int createdLeases = 0,
      createdTasks = 0,
      rejectedPrompts = 0,
      deletedLeases = 0;
  final delivered = <String>[];

  http.Client client() => _Transport(this);
  Map<String, Object?> get task => {
    'id': 'task-1',
    'workspaceId': 'workspace-1',
    'title': 'Stored task',
    'active': externalLease || !retired,
    'activeLeaseRef': externalLease ? 'lease-2' : (retired ? null : 'lease-1'),
    'events': [
      {
        'seq': 1,
        'method': 'assistant.text',
        'params': {'text': 'Earlier reply'},
      },
      {'seq': 2, 'method': 'session.idle', 'params': {}},
      if (retired) {'seq': 3, 'method': 'lease.closed', 'params': {}},
      if (externalLease || externalCompleted)
        {
          'seq': 4,
          'method': 'user.text',
          'params': {'text': 'A prompt from another device'},
        },
      if (externalCompleted) ...[
        {
          'seq': 5,
          'method': 'assistant.text',
          'params': {'text': 'Completed elsewhere'},
        },
        {'seq': 6, 'method': 'session.idle', 'params': {}},
      ],
    ],
  };

  Future<http.StreamedResponse> serve(
    http.BaseRequest request,
    List<StreamController<List<int>>> streams,
  ) async {
    expectSync(request.headers['Authorization'], 'Bearer qa-token');
    final path = request.url.path.replaceFirst(
      '/api/openmuse/remote-agent/v1',
      '',
    );
    http.StreamedResponse json(Object value, [int status = 200]) =>
        http.StreamedResponse(
          Stream.value(utf8.encode(jsonEncode(value))),
          status,
        );
    const inbox = '/leases/lease-2/attachments/';
    if (path.startsWith(inbox)) {
      final suffix = path.substring(inbox.length);
      if (suffix == 'capabilities')
        return json({
          'version': 1,
          'chunk': 2,
          'extensions': ['txt'],
          'maxFile': 8,
          'maxTotal': 16,
        });
      if (request.method == 'PUT') {
        expectSync(suffix, '$batch/0/${upload.length}');
        expectSync(request.headers['content-type'], 'application/octet-stream');
        upload.addAll((request as http.Request).bodyBytes);
        return json({'offset': upload.length});
      }
      if (suffix == '$batch/seal') {
        expectSync(upload.length, 4);
        return json({'state': 'ready'});
      }
      batch = suffix;
      return json({'state': 'uploading'}, 201);
    }
    if (path == '/workspaces') await workspaceGate?.future;
    if (path == '/workspaces')
      return json({
        'workspaces': [
          {'id': 'workspace-1', 'title': 'My Workspace'},
        ],
        'recipient': 'QA model recipient',
        if (quote != null) 'managedQuote': quote,
      });
    if (path == '/tasks' && request.method == 'GET') {
      await sidebarGate?.future;
      return json({
        'tasks': [task],
      });
    }
    if (path == '/tasks' && request.method == 'POST') {
      createdTasks++;
      if (handoff != null) return json({'id': 'task-2'});
      throw StateError('Renewal must retain the existing task');
    }
    if (path == '/tasks/task-2')
      return json({
        ...task,
        'id': 'task-2',
        'activeLeaseRef': null,
        'events': [],
      });
    if (path == '/tasks/task-1') {
      if (handoff != null && attempts > 0) {
        handoffReads++;
        if (handoff == 'replaced')
          return json({...task, 'activeLeaseRef': 'other'});
        if (handoff == 'running') {
          return json({
            ...task,
            'events': [
              {
                'seq': 3,
                'method': 'user.text',
                'params': {'text': 'working'},
              },
            ],
          });
        }
        if (handoffReads == 1) return json(task);
        retired = handoffReads >= 3;
        return json(
          {...task}
            ..remove('activeLeaseRef')
            ..remove('active'),
        );
      }
      taskReads++;
      await taskGate?.future;
      if (retired && denyTaskAfterExpiry)
        return json({'error': 'NOT_FOUND'}, 404);
      if (pauseEvents && delivered.isNotEmpty) {
        return json({
          ...task,
          'activeLeaseRef': detailLease ?? 'lease-2',
          'events': [
            ...task['events'] as List,
            {
              'seq': 4,
              'method': 'user.text',
              'params': {'text': delivered.single},
            },
            {
              'seq': 5,
              'method': 'assistant.text',
              'params': {'text': 'From task journal'},
            },
            {'seq': 6, 'method': 'session.idle', 'params': {}},
          ],
        });
      }
      return json(task);
    }
    if (path == '/leases' && request.method == 'POST') {
      attempts++;
      if (handoff != null) {
        if (attempts == 1) return json({'error': 'ACCOUNT_LEASE_LIMIT'}, 409);
        return json({'leaseRef': 'next'});
      }
      expectSync(
        jsonDecode((request as http.Request).body)['taskId'],
        'task-1',
      );
      approval =
          jsonDecode(request.body)['managedQuote'] as Map<String, dynamic>?;
      if (revoke) {
        quote = {'accepted': false, 'consentScope': 'new'};
        return json({}, 409);
      }
      if (rejectLease case final code?)
        return json({
          'error': code == 409 ? 'ACCOUNT_LEASE_LIMIT' : 'INSUFFICIENT_POINTS',
        }, code);
      createdLeases++;
      return json({'leaseRef': 'lease-2'});
    }
    if (request.method == 'DELETE') {
      deletedLeases++;
      return json({'released': true});
    }
    if (path.endsWith('/prompt')) {
      if (batch != null) {
        expectSync(
          jsonDecode((request as http.Request).body)['batchId'],
          batch,
        );
        expectSync(upload.length, 4);
      }
      promptCount++;
      if (lostAck) {
        if (committed) delivered.add('test');
        return json({}, 408);
      }
      if (path.contains('lease-1') || rejectReplacement) {
        retired = true;
        rejectedPrompts++;
        return json({'error': 'LEASE_EXPIRED'}, 410);
      }
      delivered.add(
        jsonDecode((request as http.Request).body)['text'] as String,
      );
      return json({'accepted': true});
    }
    if (path.endsWith('/events')) {
      if (path.contains('lease-1') && expireOnWatch) {
        retired = true;
        return json({'error': 'LEASE_EXPIRED'}, 410);
      }
      final stream = StreamController<List<int>>();
      streams.add(stream);
      if (path.contains('lease-2')) {
        replacementWatchCursor = request.url.queryParameters['after'];
        if (!replacementSubscribed.isCompleted)
          replacementSubscribed.complete();
        if (pauseEvents) {
          pausedStream = stream;
          return http.StreamedResponse(stream.stream, 200);
        }
        final cursor = int.parse(replacementWatchCursor ?? '0');
        final replySequence = externalLease ? 5 : 4;
        for (final frame in [
          if (cursor < 3) {'seq': 3, 'method': 'lease.closed', 'params': {}},
          {
            'seq': replySequence,
            'method': 'assistant.text',
            'params': {'text': 'Continued reply'},
          },
          {'seq': replySequence + 1, 'method': 'session.idle', 'params': {}},
        ]) {
          stream.add(utf8.encode('data: ${jsonEncode(frame)}\n\n'));
        }
      }
      return http.StreamedResponse(stream.stream, 200);
    }
    throw StateError('Unexpected route: ${request.method} $path');
  }
}

class _Transport extends http.BaseClient {
  _Transport(this.server);
  final _Server server;
  final streams = <StreamController<List<int>>>[];
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      server.serve(request, streams);
  @override
  void close() {
    for (final stream in streams) {
      if (!stream.isClosed) unawaited(stream.close());
    }
  }
}
