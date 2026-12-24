import 'dart:io';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_i18n/openmuse_i18n.dart';
import 'package:openmuse_mobile/workbuddy/workbuddy_controller.dart';
import 'package:openmuse_mobile/workbuddy/workbuddy_models.dart';
import 'package:openmuse_mobile/workbuddy/workbuddy_shell.dart';
import 'package:openmuse_mobile/workbuddy/workbuddy_theme.dart';
import 'package:openmuse_remote_agent/openmuse_remote_agent.dart';

void main() {
  for (final width in [390.0, 320.0, 720.0, 1440.0]) {
    testWidgets('Desktop run settings and device choices at $width', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final locale = OpenMuseLocaleController(initialTag: 'en');
      final controller = WorkBuddyController(strings: locale.strings);
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
        locale.dispose();
      });
      void addDesktop() => controller.upsertDevice(
        WbDevice(
          id: 'paired.demo',
          name: width == 390
              ? 'MacBook Pro'
              : 'Desktop with a very long device name',
          kind: WbDeviceKind.local,
        ),
      );

      Finder byKey(String key) => find.byKey(ValueKey(key));
      final config = DeploymentBundle.parse(
        File(
          '../../packages/openmuse_runtime_config/assets/deployments/global-us.json',
        ).readAsStringSync(),
      ).snapshot;
      Widget scope(Widget child) => width == 720
          ? child
          : RuntimeConfigScope(config: config, child: child);
      await tester.pumpWidget(
        scope(
          OpenMuseLocaleScope(
            controller: locale,
            child: MaterialApp(
              theme: workBuddyTheme(brightness: Brightness.light),
              locale: locale.locale,
              supportedLocales: locale.supportedLocales,
              localizationsDelegates: [
                OpenMuseStringsDelegate(locale.catalog),
                ...GlobalMaterialLocalizations.delegates,
              ],
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(width == 320 ? 1.5 : 1),
                ),
                child: child!,
              ),
              home: WorkBuddyShell(
                controller: controller,
                remoteAgentEndpoint: RemoteAgentEndpoint(
                  Uri.parse('https://cloud.example.test'),
                  ({bool forceRefresh = false}) async => null,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(byKey('wb-menu'));
      await tester.pumpAndSettle();
      expect(byKey('wb-drawer-close'), findsOneWidget);
      await tester.tap(byKey('wb-drawer-close'));
      await tester.pumpAndSettle();
      expect(controller.drawerOpen, isFalse);
      await tester.tap(byKey('cloud-more'));
      await tester.pumpAndSettle();
      expect(find.text('Task run settings'), findsOneWidget);
      expect(byKey('wb-pick-workspace'), findsNothing);
      expect(byKey('wb-pick-permission'), findsNothing);
      expect(byKey('wb-cloud-usage'), findsNothing);
      await tester.tap(byKey('wb-pick-device'));
      await tester.pumpAndSettle();
      expect(byKey('wb-unbound'), findsOneWidget);
      expect(byKey('cloud-device-choice'), findsOneWidget);
      await tester.tap(byKey('wb-show-pair-guide'));
      await tester.pumpAndSettle();
      if (width == 720) {
        expect(byKey('wb-copy-download'), findsNothing);
      } else {
        final site = (config.json['origins'] as Map)['website'] as String;
        expect(
          find.text(Uri.parse(site).resolve('/download').toString()),
          findsOneWidget,
        );
        expect(byKey('wb-copy-download'), findsOneWidget);
      }
      expect(byKey('wb-pair-account'), findsOneWidget);
      expect(byKey('wb-pair-help'), findsOneWidget);
      await tester.ensureVisible(byKey('wb-retry-desktop'));
      await tester.pumpAndSettle();
      await tester.tap(byKey('wb-retry-desktop'));
      await tester.pumpAndSettle();
      expect(
        find.text(locale.strings.mobileDesktopLoginFirst()),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      addDesktop();
      await tester.pumpAndSettle();
      expect(byKey('wb-pair-guide'), findsNothing);
      expect(byKey('wb-device-select-paired.demo'), findsOneWidget);
      await tester.tap(byKey('wb-device-select-paired.demo'));
      await tester.pumpAndSettle();
      expect(controller.selectedDeviceId, 'paired.demo');
      await tester.tap(byKey('wb-device-workspace'));
      await tester.pumpAndSettle();
      expect(find.text('Choose'), findsOneWidget);
      expect(find.text('Default'), findsOneWidget);
      expect(
        tester.getSize(byKey('wb-run-settings-handle')),
        const Size(42, 4),
      );
      expect(tester.takeException(), isNull);
      await tester.tap(byKey('wb-pick-device'));
      await tester.pumpAndSettle();
      expect(find.text('Task run settings'), findsNothing);
      expect(find.text('Choose a device'), findsOneWidget);
      expect(find.text('Your computer'), findsNothing);
      expect(byKey('wb-selected-device'), findsOneWidget);
      expect(
        tester.getTopLeft(byKey('cloud-device-choice')).dy,
        lessThan(tester.getTopLeft(byKey('wb-device-select-paired.demo')).dy),
      );
      expect(tester.takeException(), isNull);
      await tester.tap(byKey('wb-device-chooser-close'));
      await tester.pumpAndSettle();
      expect(controller.selectedDeviceId, 'paired.demo');

      controller.selectDevice(kCloudDeviceId);
      await tester.pumpAndSettle();
      expect(byKey('cloud-new-task'), findsOneWidget);
      for (final key in ['wb-menu', 'cloud-new-task', 'cloud-more']) {
        expect(tester.getSize(byKey(key)), const Size.square(44));
      }
      await tester.tap(byKey('cloud-more'));
      await tester.pumpAndSettle();
      expect(byKey('wb-pick-workspace'), findsNothing);
      expect(byKey('wb-pick-permission'), findsNothing);
      await tester.tap(byKey('wb-cloud-usage'));
      await tester.pumpAndSettle();
      expect(find.text(locale.strings.commonCloudUsage()), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });
  }
}
