import 'package:muse_dsh_conversation_core/muse_dsh_conversation_core.dart';
import 'package:muse_dsh_conversation_protocol/muse_dsh_conversation_protocol.dart';
import 'package:test/test.dart';

DshWireEvent event(String type, int seq, JsonMap data) =>
    DshWireEvent.fromJson({'type': type, 'seq': seq, 'time': 1, 'data': data});
void main() {
  test(
    'web input excludes hidden prompt records and preserves supported tool activity',
    () async {
      final store = DshConversationStore();
      addTearDown(store.dispose);
      store.apply(
        DshSnapshotFrame(
          header: {'id': 'session'},
          cursor: 3,
          records: [
            event('system/message', 1, {
              'content': [
                {'type': 'text', 'text': 'private-system'},
              ],
            }),
            event('user/message', 2, {
              'content': [
                {'type': 'text', 'text': 'hello'},
              ],
            }),
            event('tool/call', 3, {
              'turn': 1,
              'step': 1,
              'callId': 'call',
              'name': 'read',
              'arguments': '{}',
            }),
          ],
          hasMore: false,
          projections: {},
        ),
      );
      final data = store.webProjection();
      expect(data['unsupported'], false);
      final records = data['events'] as List;
      expect(records.map((e) => (e as Map)['type']), [
        'user/message',
        'tool/call',
      ]);
      expect(data.toString(), isNot(contains('private-system')));
      store.apply(
        DshEventFrame(
          event('goal/change', 4, {
            'operation': 'set',
            'goal': {
              'objective': 'requires native contribution',
              'phase': 'active',
            },
          }),
        ),
      );
      expect(store.webProjection()['unsupported'], true);
    },
  );
  test(
    'live assistant projection settles before exposing durable final message',
    () async {
      final store = DshConversationStore();
      addTearDown(store.dispose);
      store.apply(
        const DshSnapshotFrame(
          header: {'id': 'session'},
          cursor: 0,
          records: [],
          hasMore: false,
          projections: {},
        ),
      );
      store.apply(
        const DshAssistantStreamFrame({
          'type': 'start',
          'attemptId': 'attempt',
          'startedAfterSeq': 0,
        }),
      );
      store.apply(
        const DshAssistantStreamFrame({
          'type': 'chunk',
          'attemptId': 'attempt',
          'chunk': {'type': 'text-delta', 'text': 'answer'},
        }),
      );
      expect(store.webProjection()['live'], isNotEmpty);
      store.apply(
        DshEventFrame(
          event('assistant/message', 1, {
            'turn': 1,
            'step': 1,
            'message': {
              'content': [
                {'type': 'text', 'text': 'answer'},
              ],
            },
          }),
        ),
      );
      store.apply(
        const DshAssistantStreamFrame({
          'type': 'end',
          'attemptId': 'attempt',
          'outcome': {'kind': 'committed'},
        }),
      );
      expect(store.webProjection()['live'], isEmpty);
    },
  );
}
