import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'resource_close_barrier_test.dart' as fixture;

void main() {
  testWidgets(
    'more menu invokes plugin action and shows real version and collaboration availability',
    (tester) async {
      final session = fixture.session();
      addTearDown(session.dispose);
      var invoked = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            appBar: AppBar(
              actions: [
                ResourceEditorMoreMenu(
                  session: session,
                  actions: [
                    ResourceEditorMenuAction(
                      id: 'remote-ls',
                      title: '开启远程 LS',
                      icon: Icons.code,
                      invoke: (_) async {
                        invoked = true;
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
      Future<void> menu(String title) async {
        await tester.tap(find.byKey(const ValueKey('resource-editor-more')));
        await tester.pumpAndSettle();
        await tester.tap(find.text(title));
        await tester.pumpAndSettle();
      }

      await menu('开启远程 LS');
      expect(invoked, true);
      await menu('查看版本');
      expect(
        find.textContaining(session.record.version.digest),
        findsOneWidget,
      );
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      await menu('查看文件协作信息');
      expect(find.textContaining('当前资源来源未提供在线协作者信息'), findsOneWidget);
      expect(find.textContaining(session.record.sourceLabel), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
