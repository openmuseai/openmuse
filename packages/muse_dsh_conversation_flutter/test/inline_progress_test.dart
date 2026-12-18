import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muse_dsh_conversation_core/muse_dsh_conversation_core.dart';
import 'package:muse_dsh_conversation_flutter/muse_dsh_conversation_flutter.dart';
import 'package:muse_dsh_conversation_protocol/muse_dsh_conversation_protocol.dart';

void main() {
  late DshConversationStore store;
  setUp(() => store = DshConversationStore());
  tearDown(() => store.dispose());
  Widget screen(int revision, {double height = 400}) => MaterialApp(
    home: Scaffold(
      body: SizedBox(
        height: height,
        child: DshConversationSurface(
          store: store,
          showHeader: false,
          showComposer: false,
          compactMessages: true,
          submissionRevision: revision,
          activeProcessLabel: const Text('Active'),
          onSend: (text, {mode = 'queue'}) async {},
          onCancel: () async {},
          onFallbackRequested: () {},
        ),
      ),
    ),
  );
  void update(int count, {int steps = 0, String session = 'chat'}) {
    final records = <DshWireEvent>[];
    void add(String type, Map<String, dynamic> data) {
      records.add(
        DshWireEvent.fromJson({
          'seq': records.length + 1,
          'time': 0,
          'type': type,
          'data': data,
        }),
      );
    }

    for (var i = 1; i <= count; i++) {
      add('user/message', {
        'content': [
          {'type': 'text', 'text': 'Message $i'},
        ],
      });
    }
    for (var i = 0; i < steps; i++) {
      if (i.isEven) {
        add('tool/call', {
          'callId': 'c$i',
          'name': 'bash',
          'arguments': '{"command":"echo $i"}',
        });
      } else {
        add('tool/result', {
          'message': {
            'toolCallId': 'c${i - 1}',
            'content': [
              {'type': 'text', 'text': 'output $i'},
            ],
          },
        });
      }
    }
    store.apply(
      DshSnapshotFrame(
        header: {'id': session},
        cursor: records.length + 1,
        hasMore: false,
        projections: const {},
        records: records,
      ),
    );
  }

  testWidgets(
    'small viewport keeps the active label and latest command in view',
    (tester) async {
      update(8, steps: 7);
      await tester.pumpWidget(screen(1, height: 106));
      await tester.pumpAndSettle();
      final bounds = tester.getRect(
        find.byKey(const ValueKey('dsh-native.timeline')),
      );
      final label = tester.getRect(find.text('Active'));
      final latest = tester.getRect(find.textContaining('echo 6'));
      expect(label.top, greaterThanOrEqualTo(bounds.top));
      expect(latest.bottom, lessThanOrEqualTo(bounds.bottom));
      expect(latest.top, greaterThanOrEqualTo(label.bottom));
      expect(find.text('Active').hitTestable(), findsOneWidget);
      expect(find.textContaining('echo 6').hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    'local send follows through resize but background updates respect history reading',
    (tester) async {
      update(40);
      await tester.pumpWidget(screen(0));
      await tester.pumpAndSettle();
      final timeline = find.byKey(const ValueKey('dsh-native.timeline'));
      ScrollPosition position() =>
          tester.widget<ListView>(timeline).controller!.position;
      expect(position().extentAfter, 0);
      await tester.drag(timeline, const Offset(0, 280));
      await tester.pumpAndSettle();
      final old = position().pixels;
      expect(position().extentAfter, greaterThan(160));
      update(41);
      await tester.pumpAndSettle();
      expect(position().pixels, old);
      update(42, steps: 1);
      await tester.pumpWidget(screen(1, height: 210));
      await tester.pumpAndSettle();
      expect(position().extentAfter, 0);
      expect(find.text('Active').hitTestable(), findsOneWidget);
      for (final h in [450.0, 180.0, 380.0]) {
        await tester.pumpWidget(screen(1, height: h));
        await tester.pumpAndSettle();
        expect(position().extentAfter, 0);
      }
    },
  );
  testWidgets(
    'collapse survives result replacement and next call, scoped to session',
    (tester) async {
      update(1, steps: 1);
      await tester.pumpWidget(screen(1));
      await tester.pumpAndSettle();
      expect(find.textContaining('echo 0'), findsOneWidget);
      await tester.tap(find.textContaining('echo 0'));
      await tester.pumpAndSettle();
      expect(find.textContaining('echo 0'), findsOneWidget);
      expect(find.textContaining('"command"'), findsNothing);
      await tester.tap(find.text('Active'));
      await tester.pumpAndSettle();
      for (final i in [2, 3]) {
        update(1, steps: i);
        await tester.pumpAndSettle();
        expect(find.text("Active"), findsOneWidget);
        expect(find.textContaining("echo 0"), findsNothing);
      }
      expect(find.text('Active'), findsOneWidget);
      expect(find.textContaining('echo 2'), findsNothing);
      await tester.tap(find.text('Active'));
      await tester.pumpAndSettle();
      expect(find.textContaining('echo 2'), findsOneWidget);
      await tester.tap(find.textContaining('echo 0'));
      await tester.pumpAndSettle();
      expect(find.text('output 1'), findsOneWidget);
      await tester.tap(find.text('Active'));
      await tester.pumpAndSettle();
      update(1, steps: 3, session: 'different');
      await tester.pumpAndSettle();
      expect(find.textContaining('echo 0'), findsOneWidget);
    },
  );
}
