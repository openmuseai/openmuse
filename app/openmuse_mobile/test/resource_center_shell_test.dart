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
      expect(center.draft.items.single.record.identity, record.identity);
      expect(find.text('Paste resource'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      buddy.dispose();
      locale.dispose();
    },
  );
  testWidgets(
    'Tasks composer and tabs remain bottom aligned with resource drafts and keyboard transitions',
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
      for (final attached in [false, true]) {
        if (attached) center.draft.attach(record);
        for (final keyboard in [0.0, 300.0, 0.0]) {
          final safeBottom = keyboard == 0 ? 24.0 : 0.0;
          tester.view.padding = FakeViewPadding(bottom: safeBottom);
          tester.view.viewPadding = const FakeViewPadding(bottom: 24);
          tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
          buddy.selectTab(WbTab.home);
          await tester.pumpAndSettle();
          final homeBottom = tester
              .getBottomLeft(find.byKey(const ValueKey('wb-tab-Home')))
              .dy;
          await tester.tap(find.byKey(const ValueKey('wb-tab-Tasks')));
          await tester.pumpAndSettle();
          final tasksBottom = tester
              .getBottomLeft(find.byKey(const ValueKey('wb-tab-Tasks')))
              .dy;
          expect(
            tasksBottom,
            closeTo(homeBottom, 1),
            reason:
                'Switching to Tasks must not leave unused flex space below the tabs',
          );
          expect(
            791 - keyboard - safeBottom - tasksBottom,
            inInclusiveRange(0, 12),
          );
          final composerBottom = tester
              .getBottomLeft(
                find
                    .ancestor(
                      of: find.byKey(const ValueKey('wb-composer')),
                      matching: find.byType(DecoratedBox),
                    )
                    .first,
              )
              .dy;
          final tabsTop = tester
              .getTopLeft(find.byKey(const ValueKey('wb-tab-Tasks')))
              .dy;
          expect(tabsTop - composerBottom, inInclusiveRange(0, 32));
          expect(tester.takeException(), isNull);
        }
      }
      await tester.pumpWidget(const SizedBox.shrink());
      buddy.dispose();
      locale.dispose();
    },
  );
  testWidgets(
    'reference cards and retention controls fit above keyboard at large text sizes',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetViewInsets);
      final buddy = WorkBuddyController();
      final locale = OpenMuseLocaleController(initialTag: 'en');
      center.draft.attach(record);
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
        final retain = find.byKey(const ValueKey('resource-retain-toggle'));
        await tester.ensureVisible(retain);
        await tester.pumpAndSettle();
        expect(retain.hitTestable(), findsOneWidget);
        final keepVersions = center.draft.keepVersions;
        await tester.tap(retain);
        await tester.pumpAndSettle();
        expect(center.draft.keepVersions, !keepVersions);
        expect(
          tester
              .getBottomLeft(find.byKey(const ValueKey('wb-composer-frame')))
              .dy,
          lessThanOrEqualTo(500),
        );
        expect(
          tester.getBottomLeft(find.byKey(const ValueKey('wb-tab-Tasks'))).dy,
          lessThanOrEqualTo(500),
        );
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
}
