import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_appflowy_editor/appflowy_editor.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:openmuse_resource_center/openmuse_resource_center.dart';
import 'package:openmuse_smart_document/openmuse_smart_document.dart';
import 'package:openmuse_smart_document_plugin/openmuse_smart_document_plugin.dart';
import '../../../plugins/smart-document/test/resource_scope_test.dart'
    as fixture;
import '../../../plugins/smart-document/test/resource_inplace_recovery_test.dart'
    show until, drive;

void main() {
  testWidgets(
    'real native document in generic resource page has one toolbar, consumes panel Back and closes through original checkpoint',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(390, 844);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      final directory = (await t.runAsync(
        () => Directory.systemTemp.createTemp('smartdoc-navigation-'),
      ))!;
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (_) async => directory.path);
      SmartDocumentController? owner;
      final plugin = OpenMuseSmartDocumentPlugin(
        storeFactory: (_) async => fixture.Memory(),
        contentObserverFactory: (_, c) {
          owner = c;
          return () {};
        },
      );
      final seed = (await t.runAsync(
        () => plugin.createResource('smart-document.document', {}),
      ))!;
      var commits = 0;
      final session = fixture.session(
        seed.bytes,
        beforeCommit: () async {
          commits++;
        },
      );
      final hub = ResourceCenterHub(scope: 'test');
      final registry = OpenMusePluginRegistry(
        context: OpenMusePluginContext(
          executeHostCommand: (_, _) async => null,
        ),
      );
      final center = ResourceCenterController(hub: hub, registry: registry);
      late BuildContext home;
      await t.pumpWidget(
        MaterialApp(
          localizationsDelegates: [AppFlowyEditorLocalizations.delegate],
          supportedLocales:
              AppFlowyEditorLocalizations.delegate.supportedLocales,
          home: Builder(
            builder: (context) {
              home = context;
              return const Scaffold(body: Text('home'));
            },
          ),
        ),
      );
      final route = presentResourceEditor(
        home,
        center,
        ResourceEditorPresentation(
          ResourceHandlerChoice(plugin, plugin, plugin.resourceHandlers.single),
          session,
        ),
      );
      final close = find.byKey(const ValueKey('smart-document.mobile.close'));
      await until(t, () => close.evaluate().isNotEmpty);
      expect(find.byType(AppBar), findsNothing);
      expect(
        t
            .getSize(
              find.byKey(const ValueKey('smart-document.mobile.navigation')),
            )
            .height,
        52,
      );
      expect(t.getSize(close).width, greaterThanOrEqualTo(44));
      final original = owner!;
      await t.tap(find.text('编辑'));
      await t.pumpAndSettle();
      final view = t.widget<SmartDocumentView>(find.byType(SmartDocumentView));
      await drive(
        t,
        () => original.insertParagraph(
          'single owner survives Back🙂',
          presentation: view.presentation,
        ),
      );
      await drive(t, () => session.flushPendingChanges!());
      final committedBeforeBack = commits;
      await t.tap(find.byKey(const ValueKey('smart-document.mobile.format')));
      await t.pumpAndSettle();
      final panel = find.byKey(
        const ValueKey('smart-document.mobile.panel.format'),
      );
      expect(panel, findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(panel, findsNothing);
      expect(
        find.byKey(const ValueKey('smart-document.mobile.done')),
        findsOneWidget,
      );
      expect(find.text('home'), findsNothing);
      expect(identical(owner, original), isTrue);
      expect(session.closeFinalized, isFalse);
      expect(
        commits,
        committedBeforeBack,
        reason: 'Presentation Back must not start another resource checkpoint',
      );
      expect(original.isClosed, isFalse);
      await drive(
        t,
        () => original.insertParagraph(
          'close checkpoints latest body',
          presentation: view.presentation,
        ),
      );
      await t.tap(close);
      await until(t, () => find.text('home').evaluate().isNotEmpty);
      await route;
      expect(session.closeFinalized, isTrue);
      expect(commits, greaterThan(committedBeforeBack));
      await t.pumpWidget(const SizedBox());
      await t.runAsync(plugin.deactivate);
      session.dispose();
      center.dispose();
      registry.dispose();
      await hub.dispose();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      await t.runAsync(() => directory.delete(recursive: true));
    },
  );
}
