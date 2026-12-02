import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:openmuse_resource_center/openmuse_resource_center.dart';
import '../../openmuse_plugin_sdk/test/resource_close_barrier_test.dart'
    as fixture;

class ReadSource extends Fake implements ResourceProvider {
  ReadSource() {
    final original = fixture.session();
    record = original.record;
    original.dispose();
  }
  late final ResourceRecord record;
  bool offline = true;
  final offlineOptions = <bool>[];
  @override
  final source = ResourceSource(
    scope: 'test',
    id: 'local',
    workspace: 'w',
    mount: 'm',
    label: 'Original',
    workspaceLabel: 'W',
    mountLabel: 'M',
    deviceLabel: 'Original',
    local: false,
    canEdit: true,
  );
  @override
  bool get available => true;
  @override
  Future<ResourceContent> read(
    String resource,
    ResourceVersion? version,
    ResourceAccess access,
  ) async {
    offlineOptions.add(access.allowOfflineReplica);
    if (offline && !access.allowOfflineReplica) {
      throw const ResourceFailure('SOURCE_UNAVAILABLE');
    }
    return ResourceContent(
      ResourceRecord.fromJson({...record.toJson(), 'readOnly': offline}),
      [],
      sourceOffline: offline,
    );
  }
}

class RecoveryPlugin
    implements
        OpenMusePlugin,
        OpenMuseResourceHandlerContributor,
        OpenMuseResourceRecoveryContributor {
  final sessions = <ResourceEditorSession>[];
  @override
  final descriptor = const OpenMusePluginDescriptor(
    id: 'live.recovery.test',
    name: 'Recovery',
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
      supportsSharedPresentations: true,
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
  ) {
    if (!sessions.contains(session)) sessions.add(session);
    return BoundView(session);
  }
}

class BoundView extends StatefulWidget {
  const BoundView(this.session, {super.key});
  final ResourceEditorSession session;
  @override
  State<BoundView> createState() => BoundViewState();
}

class BoundViewState extends State<BoundView> {
  @override
  void initState() {
    super.initState();
    scheduleMicrotask(() {
      if (!mounted || !widget.session.isPresentationActive) return;
      widget.session.reportOpened();
      widget.session.reportPresentationReady();
    });
  }

  @override
  Widget build(BuildContext context) => Text(
    widget.session.allowEditing ? 'verified-editing' : 'offline-readonly',
  );
}

void main() {
  for (final pinned in [false, true]) {
    testWidgets(
      'actual resource page preserves live versus fixed-version admission; pinned=$pinned',
      (t) async {
        final hub = ResourceCenterHub(scope: 'test');
        final provider = ReadSource();
        hub.register(provider);
        final plugin = RecoveryPlugin();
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
        final route = openResourcePage(
          home,
          center,
          provider.record.reference(pin: pinned),
        );
        await t.pumpAndSettle();
        expect(find.text('offline-readonly'), findsOneWidget);
        final original = plugin.sessions.single;
        // Hub attaches the observed content version even for a live request.
        expect(original.opened.reference.version, isNotNull);
        final reconnect = find.byKey(
          const ValueKey('resource-recover-original'),
        );
        if (pinned) {
          expect(reconnect, findsNothing);
          provider.offline = false;
          expect(await original.recoverOriginalSource(), isFalse);
          expect(plugin.sessions, hasLength(1));
        } else {
          expect(reconnect, findsOneWidget);
          provider.offline = false;
          await t.tap(reconnect);
          await t.pumpAndSettle();
          expect(find.text('verified-editing'), findsOneWidget);
          expect(find.text('offline-readonly'), findsNothing);
          expect(original.allowEditing, isFalse);
          expect(original.currentPresentation.allowEditing, isTrue);
          expect(provider.offlineOptions, [true, false]);
        }
        await t.tap(find.byType(BackButton));
        await t.pumpAndSettle();
        expect(find.text('home'), findsOneWidget);
        expect(await route, isTrue);
        await t.pumpWidget(const SizedBox());
        center.dispose();
        registry.dispose();
        await hub.dispose();
      },
    );
  }
}
