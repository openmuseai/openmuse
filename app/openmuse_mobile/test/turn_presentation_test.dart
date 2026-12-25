import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muse_dsh_conversation_core/muse_dsh_conversation_core.dart';
import 'package:muse_dsh_conversation_flutter/muse_dsh_conversation_flutter.dart';
import 'package:muse_dsh_conversation_protocol/muse_dsh_conversation_protocol.dart';
import 'package:openmuse_mobile/workbuddy/attachments/attachments.dart';

DraftInput file(String extension) => DraftInput(
  extension,
  'example.$extension',
  TurnSource(extension, 1, () => Stream.value([1])),
);

void main() {
  testWidgets(
    'loading stays on tiles, only failed file retries, draft stays intact',
    (tester) async {
      final draft = AttachmentDraft()
        ..add([file('pdf'), file('mp4'), file('jpg')]);
      addTearDown(draft.dispose);
      var retries = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: draft,
              builder: (_, _) => InputStrip(draft, onRetry: () => retries++),
            ),
          ),
        ),
      );
      final height = tester.getSize(find.byType(InputStrip)).height;
      expect(find.byIcon(Icons.close), findsNWidgets(3));
      draft.freeze(() => true);
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsNWidgets(3));
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.byIcon(Icons.close), findsNothing);
      expect(() => draft.freeze(() => true), throwsA(isA<InputFailure>()));
      draft.finish(sent: false, failure: const InputFailure('upload', 1));
      await tester.pump();
      expect(find.byIcon(Icons.refresh), findsOneWidget);
      expect(tester.getSize(find.byType(InputStrip)).height, height);
      expect(retries, 0);
      await tester.tap(find.byIcon(Icons.refresh));
      expect(retries, 1);
      expect(draft.items, hasLength(3));
      expect(find.byType(SnackBar), findsNothing);
    },
  );

  testWidgets(
    'confirmed messages use session + request, separate video, replace one preview',
    (tester) async {
      final sent = SentInputs();
      final views = AttachmentViews(
        null,
        overrides: {
          'pdf': AttachmentView(
            (_) => const Icon(Icons.book),
            (_) => const Text('Replacement PDF'),
          ),
        },
      );
      final draft = AttachmentDraft()
        ..add([file('jpg'), file('pdf'), file('mp4'), file('docx')]);
      final id = draft.freeze(() => true, sessionId: 'session').id;
      final store = DshConversationStore();
      addTearDown(store.dispose);
      store.apply(
        DshSnapshotFrame(
          header: {'id': 'session'},
          cursor: 2,
          hasMore: false,
          projections: {},
          records: [
            for (final seq in [1, 2])
              DshWireEvent(
                type: 'user/message',
                seq: seq,
                time: seq,
                raw: {},
                data: {
                  'source': {'kind': 'user', 'rpcId': seq == 1 ? 'other' : id},
                  'content': [
                    {'type': 'text', 'text': 'same'},
                  ],
                },
              ),
          ],
        ),
      );
      final rows = store.snapshot.rows;
      expect(rows.last.nativeContext['requestId'], id);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: sent.wrap(
              Builder(
                builder: (context) {
                  final scope = context
                      .dependOnInheritedWidgetOfExactType<
                        DshUserMessageScope
                      >()!;
                  return Column(
                    children: [
                      for (final row in rows)
                        scope.decorate(
                          'session',
                          row.nativeContext['requestId'] as String,
                          Text(row.text),
                        ),
                      scope.decorate('another', id, const SizedBox()),
                    ],
                  );
                },
              ),
              views,
            ),
          ),
        ),
      );
      expect(find.byIcon(Icons.book), findsNothing);
      draft.finish(sent: true, history: sent);
      await tester.pump();
      expect(find.text('same'), findsNWidgets(2));
      expect(find.byIcon(Icons.book), findsOneWidget);
      expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
      expect(find.text('example.docx'), findsOneWidget);
      expect(find.byIcon(Icons.close), findsNothing);
      await tester.tap(find.byIcon(Icons.book));
      await tester.pumpAndSettle();
      expect(find.text('Replacement PDF'), findsOneWidget);
      sent.clear();
      draft.dispose();
    },
  );
}
