import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:openmuse_resource_center/openmuse_resource_center.dart';
import '../../openmuse_plugin_sdk/test/resource_close_barrier_test.dart'
    as fixture;

class Plugin implements OpenMusePlugin, OpenMuseResourceHandlerContributor {
  @override
  final descriptor = const OpenMusePluginDescriptor(
    id: 'close.test',
    name: 'Close',
    version: '1.0.0',
    runtime: OpenMusePluginRuntime.builtIn,
  );
  @override
  Future<void> activate(OpenMusePluginContext context) async {}
  @override
  Future<void> deactivate() async {}
  @override
  Widget buildEditor(BuildContext context, OpenMuseResource resource) =>
      const SizedBox();
  @override
  Widget? buildPanel(BuildContext context, String panelId) => null;
  @override
  List<ResourceHandlerSpec> get resourceHandlers => const [
    ResourceHandlerSpec(
      id: 'text',
      title: 'Text',
      mediaTypes: {'text/plain'},
      editable: true,
    ),
  ];
  @override
  Future<bool> probeResource(
    ResourceRecord record,
    ResourceOpenIntent intent,
  ) async => true;
  @override
  Widget buildResourceEditor(
    BuildContext context,
    String handlerId,
    ResourceEditorSession session,
  ) => const Text('original-owner-view');
}

class Ticket implements PreparedResourceClose {
  Ticket(this.checkpointAction, this.commitAction);
  final Future<void> Function() checkpointAction, commitAction;
  bool active = true;
  @override
  bool get isActive => active;
  @override
  Future<void> checkpoint() => checkpointAction();
  @override
  Future<void> commit() async {
    await commitAction();
    active = false;
  }

  @override
  void cancel() {
    active = false;
  }
}

void main() {
  for (final rejectCommit in [false, true]) {
    testWidgets(
      'resource page finalizes original owner before pop; rejectCommit=$rejectCommit',
      (t) async {
        final session = fixture.session(), plugin = Plugin();
        var committed = 0, checkpoints = 0;
        session.flushPendingChanges = () async {};
        session.closeParticipant = ResourceCloseParticipant(
          prepare: (_) async => Ticket(
            () async {
              checkpoints++;
            },
            () async {
              if (rejectCommit) throw StateError('final release failed');
              committed++;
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
        await t.pumpAndSettle();
        await t.tap(find.byType(BackButton));
        await t.pumpAndSettle();
        expect(checkpoints, 1);
        if (rejectCommit) {
          expect(find.text('original-owner-view'), findsOneWidget);
          expect(session.closeFinalized, isFalse);
          expect(committed, 0);
        } else {
          expect(find.text('home'), findsOneWidget);
          expect(committed, 1);
          expect(session.closeFinalized, isTrue);
          await route;
        }
        await t.pumpWidget(const SizedBox());
        session.dispose();
        center.dispose();
        registry.dispose();
        await hub.dispose();
      },
    );
  }
}
