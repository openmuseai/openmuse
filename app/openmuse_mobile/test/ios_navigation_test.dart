import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_mobile/mobile_plugins/mobile_apps_page.dart';
import 'package:openmuse_mobile/workbuddy/workbuddy_controller.dart';
import 'package:openmuse_mobile/workbuddy/workbuddy_models.dart';
import 'package:openmuse_mobile/workbuddy/workbuddy_shell.dart';
import 'package:openmuse_mobile/workbuddy/workbuddy_theme.dart';
import 'support/localized_test_app.dart';

void main() {
  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets('1.0.4 navigation and restoration on ${platform.name}', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      final c = WorkBuddyController();
      try {
        await tester.pumpWidget(
          localizedTestApp(
            theme: workBuddyTheme(),
            home: WorkBuddyShell(controller: c),
          ),
        );
        await tester.pumpAndSettle();
        final ios = platform == TargetPlatform.iOS;
        final apps = find.byKey(const ValueKey('wb-tab-应用'));
        expect(apps, ios ? findsNothing : findsOneWidget);
        expect(
          find.byType(MobileAppsPage, skipOffstage: false),
          ios ? findsNothing : findsOneWidget,
        );
        for (final tab in [
          ('首页', WbTab.home),
          ('我的', WbTab.mine),
          ('任务', WbTab.tasks),
        ]) {
          await tester.tap(find.byKey(ValueKey('wb-tab-${tab.$1}')));
          await tester.pumpAndSettle();
          expect(c.tab, tab.$2);
        }
        for (final name in ['workbench', 'discover', 'apps']) {
          await c.selectTab(WbTab.mine);
          await c.restoreTabName(name);
          await tester.pumpAndSettle();
          expect(c.tab, ios ? WbTab.tasks : WbTab.apps);
        }
        await c.selectTab(WbTab.apps);
        await tester.pumpAndSettle();
        expect(c.tab, ios ? WbTab.tasks : WbTab.apps);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        c.dispose();
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }
}
