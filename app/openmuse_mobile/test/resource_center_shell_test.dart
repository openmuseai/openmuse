import 'package:openmuse_cloud_workspace_plugin/openmuse_cloud_workspace_plugin.dart';
import 'dart:async';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openmuse_remote_agent/openmuse_remote_agent.dart';
import 'package:openmuse_mobile/workbuddy/task_file_preview.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_i18n/openmuse_i18n.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:openmuse_resource_center_host/openmuse_resource_center_host.dart';
import 'package:openmuse_resource_notes/openmuse_resource_notes.dart';
import 'package:openmuse_mobile/workbuddy/workbuddy_controller.dart';
import 'package:openmuse_mobile/workbuddy/workbuddy_models.dart';
import 'package:openmuse_mobile/workbuddy/workbuddy_shell.dart';
import 'package:openmuse_mobile/workbuddy/attachments/attachments.dart';
import 'support/design_fixture.dart';

void main() {
  late Directory root;
  late NativeResourceCenter center;
  late OpenMusePluginRegistry registry;
  late ResourceRecord record;
  Completer<ResourceRecord>? preview;
  setUp(() async {
    preview = null;
    PackageInfo.setMockInitialValues(
      appName: 'OpenMuse',
      packageName: 'com.openmuseai.mobile',
      version: '1.0.0',
      buildNumber: '14',
      buildSignature: '',
    );
    root = await Directory.systemTemp.createTemp('resource-keyboard-');
    registry = OpenMusePluginRegistry(
      context: OpenMusePluginContext(executeHostCommand: (a, b) async => null),
    );
    registry.install(OpenMuseResourceNotesPlugin());
    await registry.activate('com.openmuse.resource-notes');
    center = await NativeResourceCenter.open(
      scope: 'keyboard-test',
      deviceRef: 'phone-1',
      deviceLabel: 'This phone',
      registry: registry,
      storageRoot: root,
      canOpenLegacy: (item) async =>
          preview != null && item.name == 'Lake.pptx',
      openLegacy: (item, content) async {
        preview!.complete(item);
        return true;
      },
      historyStore: MemoryResourceStateStore(),
    );
    record = await center.documents.create(
      parentRef: 'root',
      name: 'Project brief with a longer title.md',
      mediaType: 'text/markdown',
      bytes: [65],
      idempotencyKey: 'fixture',
      access: center.hub.access('setup'),
    );
  });
  tearDown(() async {
    await center.close();
    registry.dispose();
    await root.delete(recursive: true);
  });
  testWidgets(
    'cloud task card creates an immutable snapshot with pinned provenance',
    (tester) async {
      final task = 'a' * 64, ref = 'b' * 64;
      const type =
          'application/vnd.openxmlformats-officedocument.presentationml.presentation';
      final bytes = utf8.encode('synthetic snapshot');
      final digest = resourceDigest(bytes);
      // Reproduce a cached pre-upgrade card before the gateway recovered
      // the original name from a Bash receipt. Its version must stay intact.
      final prior = ResourceReference(
        identity: ResourceIdentity(
          scope: center.hub.scope,
          source: 'cloud-agent',
          workspace: 'work',
          mount: task,
          resource: ref,
        ),
        version: ResourceVersion(revision: digest, digest: digest),
      );
      final oldName = 'OpenMuse-${ref.substring(0, 12)}.pptx';
      await tester.runAsync(
        () => center.snapshots.create(
          parentRef: 'root',
          name: oldName,
          mediaType: type,
          bytes: bytes,
          provenance: prior,
          idempotencyKey:
              'task-${resourceDigest(prior.toUri().toString().codeUnits)}',
          access: center.hub.access('task-preview'),
        ),
      );
      var downloads = 0;
      final agent = http.runWithClient(
        () => RemoteAgentController(
          endpoint: RemoteAgentEndpoint(
            Uri.parse('https://example.test'),
            ({bool forceRefresh = false}) async => 'test',
          ),
        ),
        () => MockClient((req) async {
          if (req.url.path.endsWith('/workspaces')) {
            return http.Response(
              jsonEncode({
                'workspaces': [
                  {'id': 'work', 'title': 'Office'},
                ],
                'tasks': [
                  {'id': task, 'workspaceId': 'work', 'title': 'Slides'},
                ],
              }),
              200,
            );
          }
          if (req.url.path.endsWith('/tasks/$task')) {
            return http.Response(
              jsonEncode({
                'events': [
                  {
                    'seq': 1,
                    'method': 'user.text',
                    'params': {'text': 'Slides'},
                  },
                  {
                    'seq': 2,
                    'method': 'artifact.ready',
                    'params': {
                      'name': 'Lake.pptx',
                      'revision': digest,
                      'mediaType': type,
                      'resourceRef': ref,
                    },
                  },
                  {
                    'seq': 3,
                    'method': 'assistant.text',
                    'params': {'text': '[Lake.pptx](Lake.pptx)'},
                  },
                  {'seq': 4, 'method': 'session.idle', 'params': {}},
                ],
              }),
              200,
            );
          }
          expect(
            req.url.path,
            endsWith('/tasks/$task/resources/$ref/download'),
          );
          downloads++;
          return http.Response.bytes(
            bytes,
            200,
            headers: {
              'etag': '"$digest"',
              'content-type': 'application/octet-stream',
            },
          );
        }),
      );
      addTearDown(agent.dispose);
      await agent.load();
      await tester.pumpWidget(
        DesignHost(
          locale: OpenMuseLocaleController(initialTag: 'en'),
          brightness: Brightness.light,
          home: Scaffold(
            body: TaskFilePreview(
              agent: agent,
              resources: center,
              onEdit: (_) {},
              onRetry: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final card = find.byKey(
        const ValueKey('dsh-native.presented.open:Lake.pptx'),
      );
      expect(card, findsOneWidget);
      final snapshot = await tester.runAsync(() async {
        // Listing can see the file while the progress dialog is still waiting
        // for real disk I/O. Wait for the reader to receive the pinned file.
        final opened = preview = Completer<ResourceRecord>();
        await tester.tap(card);
        final item = await opened.future.timeout(const Duration(seconds: 5));
        expect(item.readOnly, isTrue);
        expect(item.version.digest, digest);
        expect(item.provenance?.identity.resource, ref);
        return center.snapshots.list('root', center.hub.access('test'));
      });
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('resource-open-cancel')), findsNothing);
      expect(downloads, 1);
      expect(
        snapshot!.entries.map((e) => e.name),
        unorderedEquals([oldName, 'Lake.pptx']),
      );
      for (final entry in snapshot.entries) {
        final file = entry.resource!;
        expect(file.readOnly, isTrue);
        expect(file.version.digest, digest);
        expect(file.provenance?.identity.resource, ref);
        expect(file.provenance?.version?.digest, digest);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('read-only preview also constrains the legacy fallback', (
    tester,
  ) async {
    final empty = OpenMusePluginRegistry(
      context: OpenMusePluginContext(executeHostCommand: (a, b) async => null),
    );
    addTearDown(empty.dispose);
    ResourceRecord? presented;
    final controller = ResourceCenterController(
      hub: center.hub,
      registry: empty,
      canOpenLegacy: (_) async => true,
      openLegacy: (item, bytes) async {
        presented = item;
        return true;
      },
    );
    addTearDown(controller.dispose);
    final locale = OpenMuseLocaleController(initialTag: 'en');
    const anchor = ValueKey('open-preview');
    await tester.pumpWidget(
      DesignHost(
        locale: locale,
        brightness: Brightness.light,
        home: const Scaffold(body: SizedBox(key: anchor)),
      ),
    );
    final context = tester.element(find.byKey(anchor));
    expect(record.readOnly, isFalse);
    final result = await tester.runAsync(
      () => openResourcePage(
        context,
        controller,
        record.reference(pin: true),
        readOnly: true,
      ),
    );
    await tester.pumpAndSettle();
    expect(result, isTrue);
    expect(presented?.readOnly, isTrue);
    expect(presented?.version, record.version);
    expect(record.readOnly, isFalse);
  });

  testWidgets(
    'resource paste appears only in the requested text-selection menu',
    (tester) async {
      var clipboardReads = 0;
      const channel = MethodChannel('io.openmuse/resource_clipboard');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'read') {
              clipboardReads++;
              return jsonEncode(record.reference(pin: true).toJson());
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final buddy = WorkBuddyController()..selectTab(WbTab.tasks);
      final locale = OpenMuseLocaleController(initialTag: 'en');
      await tester.pumpWidget(
        DesignHost(
          locale: locale,
          brightness: Brightness.light,
          home: WorkBuddyShell(
            controller: buddy,
            pluginRegistry: registry,
            resources: center,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Paste resource'), findsNothing);
      expect(clipboardReads, 0);
      await tester.tap(find.byKey(const ValueKey('wb-plus-collapsed')));
      await tester.pumpAndSettle();
      expect(find.text('Paste resource'), findsNothing);
      Navigator.of(
        tester.element(find.byKey(const ValueKey('wb-composer'))),
      ).pop();
      await tester.pumpAndSettle();
      await tester.longPress(find.byKey(const ValueKey('wb-composer')));
      await tester.pumpAndSettle();
      expect(find.text('Paste resource'), findsOneWidget);
      expect(
        clipboardReads,
        0,
        reason: 'Opening the menu must not read the resource clipboard',
      );
      await tester.runAsync(() async {
        await tester.tap(find.text('Paste resource'));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      expect(clipboardReads, 1);
      expect(
        tester
            .widget<InputStrip>(find.byType(InputStrip))
            .draft
            .items
            .single
            .key,
        record.identity.key,
      );
      expect(
        center.draft.isEmpty,
        isTrue,
        reason: 'No global share or retained draft',
      );
      expect(
        find.byKey(const ValueKey('resource-retain-toggle')),
        findsNothing,
      );
      expect(find.text('Paste resource'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      buddy.dispose();
      locale.dispose();
    },
  );
  testWidgets(
    'keyboard replaces all tabs without losing task drafts or leaving a gap',
    (tester) async {
      tester.view.physicalSize = const Size(360, 791);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      addTearDown(tester.view.resetViewInsets);
      final buddy = WorkBuddyController();
      final locale = OpenMuseLocaleController(initialTag: 'en');
      await tester.pumpWidget(
        DesignHost(
          locale: locale,
          brightness: Brightness.light,
          home: WorkBuddyShell(
            controller: buddy,
            pluginRegistry: registry,
            resources: center,
          ),
        ),
      );
      final tabs = find.byWidgetPredicate((widget) {
        final key = widget.key;
        return key is ValueKey<String> && key.value.startsWith('wb-tab-');
      });
      final taskTab = find.byKey(const ValueKey('wb-tab-Tasks'));
      final composer = find.byKey(const ValueKey('wb-composer'));
      final frame = find.byKey(const ValueKey('wb-composer-frame'));
      Future<void> keyboard(bool visible) async {
        tester.view.padding = FakeViewPadding(bottom: visible ? 0 : 24);
        tester.view.viewPadding = const FakeViewPadding(bottom: 24);
        tester.view.viewInsets = FakeViewPadding(bottom: visible ? 300 : 0);
        await tester.pumpAndSettle();
        expect(
          tabs,
          visible ? findsNothing : findsNWidgets(buddy.appsTabEnabled ? 4 : 3),
        );
        expect(tester.takeException(), isNull);
      }

      for (final attached in [false, true]) {
        buddy.selectTab(WbTab.home);
        await keyboard(true);
        await keyboard(false);
        expect(buddy.tab, WbTab.home);
        final homeBottom = tester.getBottomLeft(taskTab).dy;
        await tester.tap(taskTab);
        await tester.pumpAndSettle();
        if (attached) {
          final add = tester
              .widget<ResourceCenterView>(
                find.byType(ResourceCenterView, skipOffstage: false),
              )
              .onAddToConversation!;
          await tester.runAsync(() => add(record));
          await tester.pumpAndSettle();
          expect(find.byType(InputStrip), findsOneWidget);
        }
        await tester.enterText(composer, 'Unsent draft');
        await keyboard(true);
        expect(791 - 300 - tester.getBottomLeft(frame).dy, closeTo(8, 1));
        expect(buddy.tab, WbTab.tasks);
        expect(find.text('Unsent draft'), findsOneWidget);

        // The Android back button can hide the IME without moving focus.
        await keyboard(false);
        expect(tester.widget<TextField>(composer).focusNode!.hasFocus, isTrue);
        expect(buddy.tab, WbTab.tasks);
        expect(find.text('Unsent draft'), findsOneWidget);
        final tasksBottom = tester.getBottomLeft(taskTab).dy;
        expect(tasksBottom, closeTo(homeBottom, 1));
        expect(791 - 24 - tasksBottom, inInclusiveRange(0, 12));
        expect(
          tester.getTopLeft(taskTab).dy - tester.getBottomLeft(frame).dy,
          inInclusiveRange(0, 32),
        );
      }
      await tester.pumpWidget(const SizedBox.shrink());
      buddy.dispose();
      locale.dispose();
    },
  );
  testWidgets(
    'inline attachments replace retention controls and fit above keyboard at large text sizes',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetViewInsets);
      final buddy = WorkBuddyController();
      final locale = OpenMuseLocaleController(initialTag: 'en');
      for (final brightness in [Brightness.light, Brightness.dark]) {
        await tester.pumpWidget(
          DesignHost(
            locale: locale,
            brightness: brightness,
            textScale: 1.5,
            home: WorkBuddyShell(
              controller: buddy,
              pluginRegistry: registry,
              resources: center,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final add = tester
            .widget<ResourceCenterView>(
              find.byType(ResourceCenterView, skipOffstage: false),
            )
            .onAddToConversation!;
        await tester.runAsync(() => add(record));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('resource-retain-toggle')),
          findsNothing,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('wb-composer-frame')),
            matching: find.byType(InputStrip),
          ),
          findsOneWidget,
        );
        expect(
          tester.widget<InputStrip>(find.byType(InputStrip)).draft.items.length,
          1,
        );
        expect(
          tester
              .getBottomLeft(find.byKey(const ValueKey('wb-composer-frame')))
              .dy,
          lessThanOrEqualTo(500),
        );
        expect(find.byKey(const ValueKey('wb-tab-Tasks')), findsNothing);
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await tester.runAsync(center.close);
      buddy.dispose();
      locale.dispose();
    },
  );
  testWidgets(
    'Home storage failure exposes retry and leaves Tasks navigation usable',
    (tester) async {
      final buddy = WorkBuddyController()..selectTab(WbTab.home);
      final locale = OpenMuseLocaleController(initialTag: 'en');
      var retries = 0;
      await tester.pumpWidget(
        DesignHost(
          locale: locale,
          brightness: Brightness.light,
          home: WorkBuddyShell(
            controller: buddy,
            resourceFailure: const ResourceFailure('UNSAFE_STORAGE'),
            onRetryResources: () => retries++,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('resource-initialization-error')),
        findsOneWidget,
      );
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(retries, 1);
      await tester.tap(find.byKey(const ValueKey('wb-tab-Tasks')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('wb-composer')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      buddy.dispose();
      locale.dispose();
    },
  );
  testWidgets(
    'mobile Home groups devices and moves the active workspace plugin into Shared',
    (tester) async {
      tester.view.physicalSize = const Size(320, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final buddy = WorkBuddyController()..selectTab(WbTab.home);
      final locale = OpenMuseLocaleController(initialTag: 'en');
      final auth = DesignAuthentication();
      final plugin = OpenMuseCloudWorkspacePlugin(
        authentication: auth,
        cloudOrigin: Uri.https('example.invalid'),
        deviceId: 'test',
      );
      registry.install(plugin);
      await registry.activate(plugin.descriptor.id);
      await tester.pumpWidget(
        DesignHost(
          locale: locale,
          brightness: Brightness.light,
          textScale: 1.3,
          home: WorkBuddyShell(
            controller: buddy,
            resources: center,
            pluginRegistry: registry,
          ),
        ),
      );
      await tester.pumpAndSettle();
      Finder key(String name) => find.byKey(ValueKey(name));
      expect(key('cloud-workspace.open'), findsNothing);
      expect(key('resource-section-remote'), findsNothing);
      expect(key('resource-refresh'), findsNothing);
      expect(key('open-cloud-remote-agent'), findsNothing);
      expect(find.byType(RefreshIndicator), findsWidgets);
      await tester.tap(key('resource-new'));
      await tester.pumpAndSettle();
      expect(key('resource-destinations'), findsOneWidget);
      final before = center.hub.recent.length;
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(key('resource-destinations'), findsNothing);
      expect(center.hub.recent.length, before);
      await tester.tap(find.text('Personal'));
      await tester.pumpAndSettle();
      expect(key('resource-connect-remote'), findsOneWidget);
      final source = key('resource-source-${center.documents.source.key}');
      expect(source, findsOneWidget);
      await tester.enterText(key('resource-search'), 'unknown-device');
      await tester.pump();
      expect(source, findsNothing);
      await tester.enterText(key('resource-search'), 'phone');
      await tester.pump();
      expect(source, findsOneWidget);
      await tester.ensureVisible(key('resource-section-shared'));
      await tester.tap(key('resource-section-shared'));
      await tester.pumpAndSettle();
      expect(find.byType(MobileWorkspaceHome), findsOneWidget);
      expect(key('resource-new'), findsNothing);
      expect(key('resource-search'), findsNothing);
      await tester.tap(find.text('Personal'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(key('resource-search')).controller!.text,
        isEmpty,
      );
      expect(key('resource-new'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await registry.deactivate(plugin.descriptor.id);
      auth.dispose();
      buddy.dispose();
      locale.dispose();
    },
  );
}
