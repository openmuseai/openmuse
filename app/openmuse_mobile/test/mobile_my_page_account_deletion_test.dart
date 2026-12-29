import 'package:openmuse_i18n/openmuse_i18n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_mobile/mobile_plugins/mobile_my_page.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';

void main() {
  for (final (name, phone, expected) in [
    ('  微信昵称  ', '+8613812345678', '微信昵称'),
    (null, '+8613812345678', '138****5678'),
    ('   ', '13812345678', '138****5678'),
    ('138 1234 5678', '+8613812345678', '138****5678'),
    (null, '+442079460018', '****0018'),
    (null, null, 'test@example.com'),
  ]) {
    testWidgets('my account title for name=$name phone=$phone', (tester) async {
      final auth = _SignedInAuthentication()
        ..name = name
        ..phone = phone;
      await tester.pumpWidget(
        _localizedApp(
          home: MobileMyPage(
            themeMode: ThemeMode.system,
            onThemeMode: (_) {},
            workspaces: const [],
            deviceName: 'Test phone',
            authentication: auth,
          ),
        ),
      );
      final row = find.byKey(const ValueKey('my-account'));
      expect(
        find.descendant(of: row, matching: find.text(expected)),
        findsOneWidget,
      );
      if (phone != null) {
        expect(find.textContaining(phone), findsNothing);
        await tester.tap(row);
        await tester.pumpAndSettle();
        expect(find.text(phone), findsOneWidget);
      }
    });
  }

  testWidgets('account settings show and copy the full authenticated UUID', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const id = 'd9a9dbd6-09c2-4dca-9725-9afbad4108ef';
    final auth = _SignedInAuthentication()..subject = id.toUpperCase();
    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = call.arguments['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.pumpWidget(
      _localizedApp(
        home: MobileMyPage(
          themeMode: ThemeMode.system,
          onThemeMode: (_) {},
          workspaces: const [],
          deviceName: 'Test phone',
          authentication: auth,
        ),
      ),
    );
    expect(find.text(id), findsNothing);
    await tester.tap(find.byKey(const ValueKey('my-account')));
    await tester.pumpAndSettle();
    expect(find.text('用户 ID'), findsOneWidget);
    expect(find.text(id), findsOneWidget);
    final paragraph = tester.renderObject<RenderParagraph>(find.text(id));
    expect(paragraph.didExceedMaxLines, isFalse);
    expect(paragraph.overflow, TextOverflow.clip);
    await tester.tap(find.byKey(const ValueKey('account-user-id')));
    await tester.pumpAndSettle();
    expect(copied, id);
    expect(find.text('用户 ID 已复制'), findsOneWidget);
  });

  testWidgets('account deletion requires an explicit second confirmation', (
    tester,
  ) async {
    var requests = 0;
    final auth = _SignedInAuthentication();
    await tester.pumpWidget(
      _localizedApp(
        home: MobileMyPage(
          themeMode: ThemeMode.system,
          onThemeMode: (_) {},
          workspaces: const [],
          deviceName: 'Test phone',
          authentication: auth,
          onDeleteAccount: () async {
            requests++;
          },
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('my-account')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('my-delete-account')),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const ValueKey('my-delete-account')));
    await tester.pumpAndSettle();
    expect(requests, 0);
    expect(find.text('永久删除账户？'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(requests, 0);

    await tester.tap(find.byKey(const ValueKey('my-delete-account')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirm-delete-account')));
    await tester.pumpAndSettle();
    expect(requests, 1);

    await tester.tap(find.byKey(const ValueKey('my-account')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('my-delete-account')));
    await tester.tap(find.byKey(const ValueKey('my-delete-account')));
    await tester.pumpAndSettle();
    auth.subject = 'second-user';
    await tester.tap(find.byKey(const ValueKey('confirm-delete-account')));
    await tester.pumpAndSettle();
    expect(requests, 1);
    expect(find.textContaining('登录已过期'), findsOneWidget);
  });
}

final class _SignedInAuthentication extends ChangeNotifier
    implements OpenMuseAuthenticationController {
  String subject = 'test-user';
  String? name, phone;
  @override
  OpenMuseAuthenticationSnapshot get snapshot => OpenMuseAuthenticationSnapshot(
    phase: OpenMuseAuthenticationPhase.authenticated,
    identity: OpenMuseAuthenticatedIdentity(
      subject: subject,
      email: phone == null ? 'test@example.com' : '',
      phone: phone,
      displayName: name,
    ),
  );

  @override
  Future<String?> accessToken({bool forceRefresh = false}) async => 'test';

  @override
  Future<void> restore() async {}

  @override
  Future<void> signInWithPassword(String email, String password) async {}

  @override
  Future<void> signOut() async {}
}

Widget _localizedApp({required Widget home}) => OpenMuseLocaleScope(
  controller: OpenMuseLocaleController(
    initialTag: OpenMuseCatalog.builtIn.fallbackLocale,
  ),
  child: MaterialApp(home: home),
);
