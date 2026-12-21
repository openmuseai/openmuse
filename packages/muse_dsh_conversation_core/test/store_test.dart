import 'package:muse_dsh_conversation_core/muse_dsh_conversation_core.dart';
import 'package:muse_dsh_conversation_protocol/muse_dsh_conversation_protocol.dart';
import 'package:test/test.dart';

void main() {
  test('desktop journal events appear in native order', () {
    final store = DshConversationStore();
    store.apply(
      DshSnapshotFrame(
        header: {'id': 's-1'},
        cursor: 2,
        records: [
          _event('user/message', 1, {
            'content': [_text('from desktop')],
            'source': {'kind': 'user'},
          }),
          _event('assistant/message', 2, {
            'message': {
              'content': [_text('same journal')],
            },
          }),
        ],
        hasMore: false,
        projections: const {},
      ),
    );
    expect(store.snapshot.rows.map((row) => row.text), [
      'from desktop',
      'same journal',
    ]);
    expect(store.snapshot.phase, DshConnectionPhase.live);
  });

  test('optimistic prompt retires on matching durable rpc id', () {
    final store = DshConversationStore();
    store.beginPrompt('rpc-1', 'hello', time: 1);
    expect(store.snapshot.rows.single.pending, isTrue);
    store.apply(
      DshEventFrame(
        _event('user/message', 1, {
          'content': [_text('hello')],
          'source': {'kind': 'user', 'rpcId': 'rpc-1'},
        }),
      ),
    );
    expect(store.snapshot.rows, hasLength(1));
    expect(store.snapshot.rows.single.kind, DshConversationRowKind.user);
  });

  test('recovery snapshot retires an optimistic prompt', () {
    final store = DshConversationStore();
    store.beginPrompt('rpc-page', 'sent through relay', time: 1);
    store.apply(
      DshSnapshotFrame(
        header: const {'id': 's-page'},
        cursor: 2,
        records: [
          _event('user/message', 1, {
            'content': [_text('sent through relay')],
            'source': {'kind': 'user', 'rpcId': 'rpc-page'},
          }),
          _event('assistant/message', 2, {
            'message': {
              'content': [_text('recovered answer')],
            },
          }),
        ],
        hasMore: false,
        projections: const {},
      ),
    );

    expect(store.hasPendingPrompts, isFalse);
    expect(store.snapshot.rows.map((row) => row.text), [
      'sent through relay',
      'recovered answer',
    ]);
  });

  test('stale recovery snapshot cannot roll back a newer live event', () {
    final store = DshConversationStore();
    store.apply(
      DshEventFrame(
        _event('assistant/message', 3, {
          'message': {
            'content': [_text('newer')],
          },
        }),
      ),
    );
    store.apply(
      DshSnapshotFrame(
        header: const {'id': 's-page'},
        cursor: 2,
        records: const [],
        hasMore: false,
        projections: const {},
      ),
    );
    expect(store.snapshot.cursor, 3);
    expect(store.snapshot.rows.single.text, 'newer');
  });

  test('unknown required event becomes an element-level compatibility row', () {
    final store = DshConversationStore();
    store.apply(DshEventFrame(_event('plugin/changes-chat', 1, const {})));
    expect(store.snapshot.requiresWebFallback, isFalse);
    expect(
      store.snapshot.rows.single.kind,
      DshConversationRowKind.incompatible,
    );
    expect(store.snapshot.rows.single.text, 'plugin/changes-chat');
  });

  test('official command lifecycle events stay hidden as native controls', () {
    final store = DshConversationStore();
    store.apply(DshEventFrame(_event('command/run', 1, const {})));
    store.apply(DshEventFrame(_event('command/done', 2, const {})));
    expect(store.snapshot.rows, isEmpty);
  });

  test('tool result replaces its running call without losing arguments', () {
    final store = DshConversationStore();
    store.apply(
      DshSnapshotFrame(
        header: const {'id': 's-tools'},
        cursor: 2,
        records: [
          _event('tool/call', 1, {
            'callId': 'call-1',
            'name': 'weather',
            'arguments': '{"city":"上海"}',
          }),
          _event('tool/result', 2, {
            'message': {
              'toolCallId': 'call-1',
              'isError': false,
              'content': [
                {'type': 'text', 'text': '{"temperature":27}'},
              ],
            },
          }),
        ],
        hasMore: false,
        projections: const {},
      ),
    );

    expect(store.snapshot.rows, hasLength(1));
    expect(store.snapshot.rows.single.title, 'weather 完成');
    expect(
      ((store.snapshot.rows.single.nativeContext['tool'] as Map)['arguments']
          as Map)['city'],
      '上海',
    );
  });

  test('surface replacements remove shadowed message rows', () {
    final store = DshConversationStore();
    store.apply(
      DshSnapshotFrame(
        header: {'id': 's-1'},
        cursor: 3,
        records: [
          _event('user/message', 1, {
            'content': [_text('old')],
            'source': {'kind': 'user'},
          }),
          _event('assistant/message', 2, {
            'message': {
              'content': [_text('old answer')],
            },
          }),
          DshWireEvent.fromJson({
            'type': 'user/message',
            'seq': 3,
            'time': 3,
            'data': {
              'content': [_text('summary')],
              'source': {'kind': 'user'},
            },
            'surfaceOp': {'op': 'replace', 'startSeq': 1, 'endSeq': 2},
          }),
        ],
        hasMore: false,
        projections: const {},
      ),
    );
    expect(store.snapshot.rows.single.text, 'summary');
  });

  test('real DSH control events stay hidden and nested turn errors render', () {
    final store = DshConversationStore();
    store.apply(
      DshSnapshotFrame(
        header: const {'id': 's-real'},
        cursor: 9,
        records: [
          _realEvent(0, 'permission/preset', {'preset': 'workspace-write'}),
          _realEvent(1, 'sandbox/mode', {'mode': 'workspace-write'}),
          _realEvent(2, 'approval/policy', {'policy': 'ask'}),
          _realEvent(3, 'agent/inbox/spliced', {
            'target': 'next-turn',
            'start': 0,
            'inserted': <Object?>[],
          }),
          _realEvent(4, 'turn/start', {'turn': 1}),
          _realEvent(5, 'user/message', {
            'content': [
              {'type': 'text', 'text': 'visible prompt'},
            ],
            'source': {'kind': 'user', 'rpcId': 'desktop-1'},
          }, surfaceOp: 'append'),
          _realEvent(6, 'user/message', {
            'content': [
              {'type': 'text', 'text': 'internal runtime context'},
            ],
            'source': {'kind': 'runtime-context', 'form': 'snapshot'},
          }, surfaceOp: 'append'),
          _realEvent(7, 'session/title', {'title': 'real session'}),
          _realEvent(8, 'session/title-llm-request', {
            'messageSeqs': [5],
          }),
          _realEvent(9, 'turn/end', {
            'turn': 1,
            'reason': {
              'kind': 'error',
              'error': {'message': 'missing model key', 'code': 'MISSING_KEY'},
            },
          }),
        ],
        hasMore: false,
        projections: const {
          'values': {
            'title': 'projected session',
            'agentPreset': 'standard',
            'modelSelection': {
              'lastUsed': {
                'provider': 'deepseek',
                'model': 'deepseek-flash',
                'reasoningEffort': 'high',
              },
            },
            'permissions': {'currentValue': 'workspace-write'},
          },
        },
      ),
    );

    expect(store.snapshot.requiresWebFallback, isFalse);
    expect(
      store.snapshot.rows.map((row) => row.text),
      containsAll(<String>['visible prompt', 'missing model key']),
    );
    expect(
      store.snapshot.rows.map((row) => row.text),
      isNot(contains('internal runtime context')),
    );
    expect(store.snapshot.rows.last.detail, 'MISSING_KEY');
    expect(store.snapshot.title, 'real session');
    expect(store.snapshot.agentPreset, 'standard');
    expect(store.snapshot.model, 'deepseek-flash');
    expect(store.snapshot.provider, 'deepseek');
    expect(store.snapshot.reasoningEffort, 'high');
    expect(store.snapshot.permissionPreset, 'workspace-write');
    expect(store.snapshot.turnCount, 1);
  });

  test(
    'presented files attach to the closing assistant instead of an incompatible card',
    () {
      final store = DshConversationStore();
      store.apply(
        DshEventFrame(
          _event('deliverables/presented', 4, {
            'turn': 1,
            'callId': 'present-1',
            'files': [
              {'path': 'scripts/smoke.sh', 'description': '冒烟脚本（旧说明）'},
              {'path': 'docs/product-distribution.md', 'description': '分发说明'},
            ],
          }),
        ),
      );
      store.apply(
        DshEventFrame(
          _event('assistant/message', 6, {
            'turn': 1,
            'message': {
              'content': [
                {'type': 'text', 'text': '已把两个文件作为交付物放出。'},
              ],
            },
          }),
        ),
      );
      expect(
        store.snapshot.rows.map((row) => row.kind),
        isNot(contains(DshConversationRowKind.incompatible)),
      );
      final assistant = store.snapshot.rows.single;
      final presented = assistant.nativeContext['presented'] as List;
      expect(presented, hasLength(2));
      expect(presented.first['name'], 'smoke.sh');
      expect(presented.first['index'], 0);
      expect(presented.first['seq'], 4);
    },
  );

  test('late files retain their own coordinates across turns and replay', () {
    final store = DshConversationStore();
    void add(String type, int seq, Map<String, Object?> data) =>
        store.apply(DshEventFrame(_event(type, seq, data)));
    const path = 'exports/Spring Plan.pptx';
    final reply = {
      'message': {
        'content': [_text('ready')],
      },
    };
    add('assistant/message', 1, {'turn': 1, ...reply});
    add('user/message', 2, {'turn': 2});
    add('deliverables/presented', 3, {
      'turn': 2,
      'files': [
        {'path': path},
      ],
    });
    expect(store.snapshot.rows.last.seq, 3);
    add('deliverables/presented', 4, {
      'turn': 1,
      'files': [
        {'path': path},
      ],
    });
    add('deliverables/presented', 5, {
      'turn': 1,
      'files': [
        {},
        {'path': path},
      ],
    });
    add('assistant/message', 6, reply);
    add('assistant/message', 6, reply);
    final rows = store.snapshot.rows;
    expect(rows.map((r) => r.seq), [1, 2, 6]);
    final first = (rows.first.nativeContext['presented'] as List).single;
    expect(first['seq'], 5);
    expect(first['index'], 1);
    expect((rows.last.nativeContext['presented'] as List).single['seq'], 3);
  });

  test('a file-only reply stays with its unnumbered user turn', () {
    final store = DshConversationStore();
    store.apply(DshEventFrame(_event('user/message', 1, {})));
    store.apply(
      DshEventFrame(
        _event('deliverables/presented', 2, {
          'files': [
            {'path': 'slides.pptx'},
          ],
        }),
      ),
    );
    store.apply(DshEventFrame(_event('user/message', 3, {})));
    store.apply(DshEventFrame(_event('assistant/message', 4, {})));
    final rows = store.snapshot.rows;
    expect((rows[1].nativeContext['presented'] as List).single['seq'], 2);
    expect(rows.last.nativeContext, isNot(contains('presented')));
  });

  test('todo and goal events use their official cards', () {
    final store = DshConversationStore();
    store.apply(
      DshEventFrame(
        _event('todo/write', 2, {
          'todos': [
            {'content': '改标签', 'status': 'in_progress'},
            {'content': '改标签', 'status': 'pending'},
            {'content': '核对脚本', 'status': 'completed'},
          ],
        }),
      ),
    );
    store.apply(
      DshEventFrame(
        _event('goal/change', 3, {
          'operation': 'create',
          'goal': {'objective': '对齐独立域名', 'phase': 'active'},
        }),
      ),
    );
    store.apply(
      DshEventFrame(
        _event('goal/change', 4, {
          'operation': 'clear',
          'cleared': {'id': 'g-1', 'revision': 1},
        }),
      ),
    );
    expect(store.snapshot.rows.map((row) => row.nativeKey), [
      'todo/write',
      'goal/change',
    ]);
    expect(
      (store.snapshot.rows.first.nativeContext['todos'] as List),
      hasLength(2),
    );
  });
}

DshWireEvent _realEvent(
  int seq,
  String type,
  Map<String, Object?> data, {
  Object? surfaceOp,
}) => DshWireEvent.fromJson({
  'type': type,
  'seq': seq,
  'time': seq + 1,
  'data': data,
  if (surfaceOp != null) 'surfaceOp': surfaceOp,
});

DshWireEvent _event(String type, int seq, Map<String, Object?> data) =>
    DshWireEvent.fromJson({
      'type': type,
      'seq': seq,
      'time': seq,
      'data': data,
      'surfaceOp': 'append',
    });

Map<String, Object?> _text(String value) => {'type': 'text', 'text': value};
