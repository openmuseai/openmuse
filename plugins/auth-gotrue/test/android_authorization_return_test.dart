import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_auth_gotrue/openmuse_auth_gotrue.dart';
import 'package:openmuse_auth_gotrue/src/android_authorization_return.dart';

void main() {
  final canceled = throwsA(
    isA<AuthFailure>().having((e) => e.kind, 'kind', AuthFailureKind.canceled),
  );
  testWidgets('cancel on return without result, ignore late responses', (
    tester,
  ) async {
    final pending = Completer<String>();
    final guard = AndroidAuthorizationReturn();
    final done = expectLater(guard.wait(() => pending.future), canceled);
    guard.didChangeAppLifecycleState(AppLifecycleState.inactive);
    guard.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await tester.pump(const Duration(seconds: 3));
    await done;
    pending.complete('late');
    await tester.pump();
  });
  testWidgets(
    'transient resume cannot cancel a provider or the callback exchange',
    (tester) async {
      final pending = Completer<String>();
      final guard = AndroidAuthorizationReturn();
      final result = guard.wait(() => pending.future);
      guard.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pump(const Duration(milliseconds: 500));
      guard.didChangeAppLifecycleState(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 22));
      guard.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pump(const Duration(milliseconds: 500));
      pending.complete('fixture');
      await tester.pump();
      expect(await result, 'fixture');
      await tester.pump(const Duration(seconds: 5));
    },
  );
  testWidgets(
    'blocked handoff with no lifecycle signal times out in foreground',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final result = AndroidAuthorizationReturn().wait(
        () => Completer<String>().future,
      );
      final done = expectLater(result, canceled);
      await tester.pump(const Duration(seconds: 11));
      await done;
    },
  );
}
