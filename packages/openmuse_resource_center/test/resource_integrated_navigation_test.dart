import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:openmuse_resource_center/openmuse_resource_center.dart';
import '../../openmuse_plugin_sdk/test/resource_close_barrier_test.dart'
    as fixture;
import 'resource_page_close_test.dart' as page;

class IntegratedPlugin extends page.Plugin
    implements ResourceEditorChromeContributor {
  @override
  bool useIntegratedResourceChrome(
    BuildContext context,
    String handlerId,
    ResourceEditorSession session,
  ) => MediaQuery.sizeOf(context).width < 700;

  @override
  Widget buildResourceEditor(
    BuildContext context,
    String handlerId,
    ResourceEditorSession session,
  ) => Builder(
    builder: (context) {
      final navigation = ResourceEditorPageNavigation.maybeOf(context)!;
      return navigation.integratedChrome
          ? TextButton(
              onPressed: navigation.closeResource,
              child: const Text('editor-close'),
            )
          : const Text('editor-with-host-toolbar');
    },
  );
}

void main() {
  for (final rejectCommit in [false, true]) {
    testWidgets(
      'explicit integrated close retains original final release barrier; reject=$rejectCommit',
      (t) async {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = const Size(390, 844);
        addTearDown(t.view.resetDevicePixelRatio);
        addTearDown(t.view.resetPhysicalSize);
        final session = fixture.session(), plugin = IntegratedPlugin();
        var checkpoints = 0, commits = 0, backRequests = 0;
        session.onNavigationBack = () async {
          backRequests++;
          return true;
        };
        session.closeParticipant = ResourceCloseParticipant(
          prepare: (_) async => page.Ticket(
            () async {
              checkpoints++;
            },
            () async {
              if (rejectCommit) throw StateError('release rejected');
              commits++;
            },
          ),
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
            ResourceHandlerChoice(
              plugin,
              plugin,
              plugin.resourceHandlers.single,
            ),
            session,
          ),
        );
        session.reportPresentationReady();
        await t.pumpAndSettle();
        expect(find.byType(AppBar), findsNothing);
        await t.tap(find.text('editor-close'));
        await t.pumpAndSettle();
        expect(
          backRequests,
          0,
          reason: 'Explicit resource close does not consume a local Back layer',
        );
        expect(checkpoints, 1);
        expect(commits, rejectCommit ? 0 : 1);
        expect(session.closeFinalized, !rejectCommit);
        expect(
          find.text(rejectCommit ? 'editor-close' : 'home'),
          findsOneWidget,
        );
        if (!rejectCommit) await route;
        await t.pumpWidget(const SizedBox());
        session.dispose();
        center.dispose();
        registry.dispose();
        await hub.dispose();
      },
    );
  }

  testWidgets(
    'Back consumes presentation before save and chrome waits for readiness and adapts to width',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(390, 844);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      final session = fixture.session(), plugin = IntegratedPlugin();
      var backRequests = 0, flushes = 0;
      session.onNavigationBack = () async => ++backRequests == 1;
      session.flushPendingChanges = () async {
        flushes++;
      };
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
      await t.pumpAndSettle();
      expect(
        find.byType(AppBar),
        findsOneWidget,
        reason: 'Loading/failing plugins retain Host navigation',
      );
      session.reportPresentationReady();
      await t.pumpAndSettle();
      expect(find.byType(AppBar), findsNothing);
      t.view.physicalSize = const Size(900, 844);
      await t.pumpAndSettle();
      expect(find.byType(AppBar), findsOneWidget);
      t.view.physicalSize = const Size(390, 844);
      await t.pumpAndSettle();
      expect(find.byType(AppBar), findsNothing);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(backRequests, 1);
      expect(flushes, 0);
      expect(find.text('editor-close'), findsOneWidget);
      expect(session.closeFinalized, isFalse);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(backRequests, 2);
      expect(flushes, 1);
      expect(find.text('home'), findsOneWidget);
      expect(session.closeFinalized, isTrue);
      await route;
      await t.pumpWidget(const SizedBox());
      session.dispose();
      center.dispose();
      registry.dispose();
      await hub.dispose();
    },
  );
}
