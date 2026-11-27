import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:openmuse_resource_center/openmuse_resource_center.dart';
import 'resource_live_recovery_test.dart' as fixture;

class _IntegratedRecoveryPlugin extends fixture.RecoveryPlugin
    implements ResourceEditorChromeContributor {
  @override
  bool useIntegratedResourceChrome(
    BuildContext context,
    String id,
    ResourceEditorSession session,
  ) => true;
  @override
  Widget buildResourceEditor(
    BuildContext context,
    String id,
    ResourceEditorSession session,
  ) => SafeArea(
    child: Column(
      children: [
        Builder(
          builder: (context) => TextButton(
            key: const ValueKey('plugin-owned-toolbar'),
            onPressed: ResourceEditorPageNavigation.maybeOf(
              context,
            )!.closeResource,
            child: const Text('plugin-close'),
          ),
        ),
        Expanded(child: super.buildResourceEditor(context, id, session)),
        TextButton(
          key: const ValueKey('plugin-owned-bottom-toolbar'),
          onPressed: () {},
          child: const Text('bottom-action'),
        ),
      ],
    ),
  );
}

void main() {
  testWidgets(
    'integrated page protects recovery banner and consumes the system top inset once',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(360, 800);
      t.view.padding = const FakeViewPadding(top: 36, bottom: 34);
      t.view.viewPadding = const FakeViewPadding(top: 36, bottom: 34);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetPadding);
      addTearDown(t.view.resetViewPadding);
      final hub = ResourceCenterHub(scope: 'test'),
          provider = fixture.ReadSource();
      hub.register(provider);
      final plugin = _IntegratedRecoveryPlugin();
      final registry = OpenMusePluginRegistry(
        context: OpenMusePluginContext(
          executeHostCommand: (_, _) async => null,
        ),
      );
      registry.install(plugin);
      await registry.activate(plugin.descriptor.id);
      final center = ResourceCenterController(hub: hub, registry: registry);
      late BuildContext home;
      await t.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              home = context;
              return const Scaffold(body: Text('home'));
            },
          ),
        ),
      );
      final route = openResourcePage(home, center, provider.record.reference());
      await t.pumpAndSettle();
      expect(find.byType(AppBar), findsNothing);
      expect(find.text('offline-readonly'), findsOneWidget);
      final bottomToolbar = find.byKey(
        const ValueKey('plugin-owned-bottom-toolbar'),
      );
      expect(t.getBottomLeft(bottomToolbar).dy, lessThanOrEqualTo(800 - 34));
      expect(t.getBottomLeft(bottomToolbar).dy, greaterThan(800 - 34 - 12));
      await t.tap(bottomToolbar);
      final reconnect = find.byKey(const ValueKey('resource-recover-original'));
      final button = t.getRect(reconnect),
          toolbar = t.getRect(
            find.byKey(const ValueKey('plugin-owned-toolbar')),
          );
      expect(
        button.top,
        greaterThanOrEqualTo(36),
        reason:
            'Host-injected recovery UI must remain below the system status bar',
      );
      expect(
        toolbar.top - button.bottom,
        lessThan(12),
        reason: 'The plugin SafeArea must not add the same top inset again',
      );
      provider.offline = false;
      await t.tap(reconnect);
      await t.pumpAndSettle();
      expect(find.text('verified-editing'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('resource-recover-original')),
        findsNothing,
      );
      expect(
        t.getTopLeft(find.byKey(const ValueKey('plugin-owned-toolbar'))).dy,
        closeTo(36, 1),
      );
      expect(provider.offlineOptions, [true, false]);
      await t.tap(find.text('plugin-close'));
      await t.pumpAndSettle();
      await route;
      expect(find.text('home'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      center.dispose();
      registry.dispose();
      await hub.dispose();
    },
  );
}
