import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_auth_gotrue/openmuse_auth_gotrue.dart';
import 'package:openmuse_mobile/mobile_ai_sharing.dart';
import 'support/localized_test_app.dart';

final class _Store implements SecureValueStore {
  final records = <String, String>{};
  bool fail = false;
  @override
  Future<void> delete(String key) async {
    records.remove(key);
  }

  @override
  Future<String?> read(String key) async => records[key];
  @override
  Future<void> write(String key, String value) async {
    if (fail) throw StateError('not available');
    records[key] = value;
  }
}

void main() {
  testWidgets(
    'enable directly from blocked tip without sending or asking again',
    (tester) async {
      final store = _Store();
      final access = MobileAiSharing(store, 'cn', 'one');
      await tester.pumpWidget(
        localizedTestApp(home: const Scaffold(body: Text('draft'))),
      );
      final ctx = tester.element(find.text('draft'));
      final first = access.request(ctx, 'Model One');
      await tester.pumpAndSettle();
      await tester.tap(find.byType(TextButton));
      await tester.pumpAndSettle();
      expect(await first, isFalse);
      expect(await access.request(ctx, 'Model Two'), isFalse);
      await tester.pumpAndSettle();
      expect(find.text('开启'), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      await tester.tap(find.text('开启'));
      await tester.pumpAndSettle();
      expect(find.text('已开启 AI 分享，请重新发送。'), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expect(
        await MobileAiSharing(store, 'cn', 'one').request(ctx, 'Cloud'),
        isTrue,
      );
      expect(find.text('draft'), findsOneWidget);
      await tester.pumpWidget(
        localizedTestApp(home: Scaffold(body: access.control())),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isTrue,
      );
    },
  );

  for (final allow in [true, false]) {
    testWidgets(
      'remembers $allow across desktop, cloud and restart; settings override',
      (tester) async {
        final store = _Store();
        MobileAiSharing session() => MobileAiSharing(store, 'us', 'one');
        final first = session();
        await tester.pumpWidget(
          localizedTestApp(home: const Scaffold(body: Text('home'))),
        );
        final ctx = tester.element(find.text('home'));
        final send = first.request(ctx, 'Provider');
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(find.textContaining('Provider'), findsNothing);
        expect(find.textContaining('当前服务商'), findsNothing);
        expect(find.textContaining('所选第三方 AI 服务商'), findsOneWidget);
        expect(await first.request(ctx, 'Another'), isFalse);
        await tester.tap(find.byType(allow ? FilledButton : TextButton));
        await tester.pumpAndSettle();
        expect(await send, allow);
        expect(await first.request(ctx, 'Another'), allow);
        first.invalidate();
        final second = session();
        expect(await second.request(ctx, 'Cloud'), allow);
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        await tester.pumpWidget(
          localizedTestApp(home: Scaffold(body: second.control())),
        );
        await tester.pumpAndSettle();
        final toggle = find.byType(SwitchListTile);
        expect(tester.widget<SwitchListTile>(toggle).value, allow);
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(tester.widget<SwitchListTile>(toggle).value, !allow);
        expect(
          await session().request(tester.element(toggle), 'Desktop'),
          !allow,
        );
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
      },
    );
  }
  testWidgets(
    'account and region isolated; dismissal, storage failure and sign-out fail closed',
    (tester) async {
      final store = _Store();
      await tester.pumpWidget(
        localizedTestApp(home: const Scaffold(body: Text('home'))),
      );
      final ctx = tester.element(find.text('home'));
      for (final who in [('cn', 'a'), ('us', 'a'), ('us', 'b')]) {
        final access = MobileAiSharing(store, who.$1, who.$2);
        final send = access.request(ctx, 'Provider');
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        if (who.$2 == 'b') {
          access.invalidate();
          await tester.tap(find.byType(FilledButton));
        } else {
          Navigator.pop(tester.element(find.byType(AlertDialog)));
        }
        await tester.pumpAndSettle();
        expect(await send, isFalse);
        expect(
          await MobileAiSharing(store, who.$1, who.$2).request(ctx, 'Next'),
          isFalse,
        );
      }
      expect(store.records.length, 3);
      store.fail = true;
      expect(
        await MobileAiSharing(store, 'cn', 'c').request(ctx, 'Next'),
        isFalse,
      );
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
    },
  );
}
