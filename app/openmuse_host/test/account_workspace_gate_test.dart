import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_host/src/host/account_workspace_gate.dart';

void main() {
  testWidgets('failed account never shows old content and supports retry', (
    tester,
  ) async {
    final ready = ValueNotifier<String?>('old');
    final failed = ValueNotifier<String?>('old');
    addTearDown(ready.dispose);
    addTearDown(failed.dispose);
    var retries = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: AccountWorkspaceGate(
          ready: ready,
          subject: () => 'new',
          failed: failed,
          onRetry: () => retries++,
          child: const Text('private workspace'),
        ),
      ),
    );
    expect(find.text('private workspace'), findsNothing);
    expect(find.byType(TextButton), findsNothing);
    failed.value = 'new';
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.tap(find.byType(TextButton));
    expect(retries, 1);
    ready.value = 'new';
    failed.value = null;
    await tester.pump();
    expect(find.text('private workspace'), findsOneWidget);
  });

  testWidgets(
    'failure focuses retry and stale actions cannot reopen an account',
    (tester) async {
      final ready = ValueNotifier<String?>('previous');
      final failed = ValueNotifier<String?>(null);
      addTearDown(ready.dispose);
      addTearDown(failed.dispose);
      var account = 'current';
      var retries = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AccountWorkspaceGate(
              ready: ready,
              failed: failed,
              subject: () => account,
              onRetry: () {
                retries++;
                failed.value = null;
              },
              child: const Text('workspace'),
            ),
          ),
        ),
      );
      failed.value = account;
      await tester.pumpAndSettle();
      final button = find.byType(TextButton);
      final oldRetry = tester.widget<TextButton>(button).onPressed!;
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is Semantics &&
              w.properties.liveRegion == true &&
              w.child is Text,
        ),
        findsOneWidget,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(retries, 1);
      oldRetry();
      expect(retries, 1);
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('workspace'), findsNothing);
      failed.value = account;
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(retries, 2);
      account = 'next';
      failed.value = account;
      oldRetry();
      expect(retries, 2);
      await tester.pumpAndSettle();
      await tester.tap(button);
      expect(retries, 3);
    },
  );
}
