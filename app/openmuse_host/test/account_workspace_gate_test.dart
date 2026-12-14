import 'package:flutter/material.dart';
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
}
