import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:openmuse_dsh_conversation_web/openmuse_dsh_conversation_web.dart';
import 'package:openmuse_mcp_app_runtime/openmuse_mcp_app_runtime.dart';
import 'package:muse_dsh_conversation_protocol/muse_dsh_conversation_protocol.dart';
import 'package:openmuse_workspace_paired/openmuse_workspace_paired.dart';
import 'package:openmuse_resource_center_host/openmuse_resource_center_host.dart';
import 'package:openmuse_mobile/main.dart' as application;
import 'package:openmuse_mobile/workbuddy/workbuddy_shell.dart';
import 'support/device_result.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized()
    ..framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  recordDeviceResult(binding);
  // A completed device suite must leave the retained application interactive.
  unawaited(
    binding.allTestsPassed.future.then((_) {
      binding.shouldPropagateDevicePointerEvents = true;
    }),
  );
  final milestones = <String>[];
  binding.reportData = {'milestones': milestones};
  Future<void> until(
    WidgetTester tester,
    bool Function() ready,
    String label, {
    int seconds = 90,
  }) async {
    final end = DateTime.now().add(Duration(seconds: seconds));
    while (!ready() && DateTime.now().isBefore(end)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump();
    }
    expect(ready(), isTrue, reason: label);
    milestones.add(label);
    debugPrint('DSH-QA milestone: $label');
  }

  testWidgets(
    'physical WebView uses the constrained link bridge and denies network access',
    (tester) async {
      final renderer = await tester.runAsync(() => DshWebRenderer.select(null));
      expect(renderer, isNotNull);
      final changes = StreamController<void>.broadcast();
      addTearDown(changes.close);
      WebViewController? web;
      String? opened;
      var fallback = false;
      final data = <String, Object?>{
        'cursor': 1,
        'events': [
          {
            'type': 'assistant/message',
            'seq': 1,
            'data': {
              'turn': 1,
              'step': 1,
              'message': {
                'content': [
                  {'type': 'text', 'text': '[Open fixture](qa/readme.txt)'},
                ],
              },
            },
          },
        ],
        'live': [],
        'optimistic': [],
        'running': false,
        'hasMore': false,
      };
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DshConversationWebSurface(
              renderer: renderer!,
              projection: (_) => data,
              changes: changes.stream,
              loadOlder: () async {},
              isCurrent: () => true,
              onFallback: () => fallback = true,
              onControllerReady: (c) => web = c,
              openLink: (target) async {
                opened = target;
              },
            ),
          ),
        ),
      );
      await until(tester, () => web != null, 'actual Android WebView created');
      var ready = false;
      for (var i = 0; i < 100 && !ready; i++) {
        final value = await tester.runAsync(
          () => web!.runJavaScriptReturningResult(
            "document.querySelector('[data-resource]')!==null",
          ),
        );
        ready = value == true || value.toString() == 'true';
        if (!ready) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await tester.pump();
        }
      }
      expect(fallback, false);
      expect(
        ready,
        true,
        reason: 'bundled renderer paints a real Android WebView',
      );
      await tester.runAsync(
        () => web!.runJavaScript(
          "document.querySelector('[data-resource]').click()",
        ),
      );
      await until(
        tester,
        () => opened != null,
        'WebView link reached restricted native bridge',
      );
      expect(opened, 'qa/readme.txt');
      final policy = await tester.runAsync(
        () => web!.runJavaScriptReturningResult(
          "document.querySelector('meta[http-equiv=\"Content-Security-Policy\"]').content",
        ),
      );
      expect(policy.toString(), contains("connect-src 'none'"));
      milestones.add(
        'synthetic journal/native WebView bridge passed; not a live Desktop claim',
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );
  testWidgets(
    'same-account Desktop reconnect, Host plugin catalog and conversation resource route',
    (tester) async {
      final support = await getApplicationSupportDirectory();
      final file = File('${support.path}/dsh-web-qa-input.json');
      await until(
        tester,
        () => file.existsSync(),
        'private QA login input available',
      );
      final input = jsonDecode(await file.readAsString()) as Map;
      final preferredSessionId = input['preferredSessionId'] as String?;
      final preferredTarget = input['preferredTarget'] as String?;
      await file.delete();
      await tester.runAsync(() => application.main());
      await tester.pump();
      await until(
        tester,
        () =>
            find
                .byType(application.OpenMuseMobileApplication)
                .evaluate()
                .isNotEmpty ||
            find.byKey(const ValueKey('legal-accept')).evaluate().isNotEmpty,
        'ordinary Mobile startup',
      );
      if (find.byKey(const ValueKey('legal-accept')).evaluate().isNotEmpty) {
        await until(
          tester,
          () => find
              .byType(application.OpenMuseMobileApplication)
              .evaluate()
              .isNotEmpty,
          'user completed ordinary first-launch consent',
          seconds: 600,
        );
      }
      final host = tester.widget<application.OpenMuseMobileApplication>(
        find.byType(application.OpenMuseMobileApplication),
      );
      final authentication = host.authenticationPlugin.authentication;
      await until(
        tester,
        () => !{
          OpenMuseAuthenticationPhase.restoring,
          OpenMuseAuthenticationPhase.submitting,
          OpenMuseAuthenticationPhase.bootstrapping,
        }.contains(authentication.snapshot.phase),
        'ordinary account restoration completed',
      );
      final identity = authentication.snapshot.identity;
      if (!authentication.snapshot.isAuthenticated ||
          identity?.email.trim().toLowerCase() !=
              (input['email'] as String).trim().toLowerCase()) {
        await tester.runAsync(
          () => authentication.signInWithPassword(
            input['email'] as String,
            input['password'] as String,
          ),
        );
      }
      input.clear();
      expect(
        authentication.snapshot.isAuthenticated,
        true,
        reason:
            'QA account authentication: ${authentication.snapshot.failureCode ?? authentication.snapshot.phase.name}',
      );
      milestones.add('same-account authenticated');
      debugPrint('DSH-QA milestone: same-account authenticated');
      final paired = host.pairedDesktopPlugin;
      await tester.runAsync(() => paired.directory!.refresh());
      await until(
        tester,
        () => paired.controller.devices.any(
          (d) =>
              d.kind == AccountDeviceKind.desktop &&
              d.online &&
              d.supportsPairedDesktop,
        ),
        'live Desktop directory',
      );
      final devices = paired.controller.devices
          .where(
            (d) =>
                d.kind == AccountDeviceKind.desktop &&
                d.online &&
                d.supportsPairedDesktop,
          )
          .toList();
      final pluginFailures = <String>[];
      final previousTraceSink = ConnectionTrace.sink;
      ConnectionTrace.sink = (line) {
        if (line.contains('dsh.bootstrap_retry_wait') && line.contains('end')) {
          milestones.add('read-only DSH bootstrap retry completed');
        }
      };
      addTearDown(() => ConnectionTrace.sink = previousTraceSink);
      DshSnapshotFrame? linkedPage;
      String? link;
      String? linkedSession;
      for (final device in devices) {
        for (var cycle = 0; cycle < 3; cycle++) {
          expect(
            await tester.runAsync(
              () => paired.controller.connectDevice(device, force: true),
            ),
            true,
            reason: 'real Desktop reconnect $cycle',
          );
          final connection = paired.controller.snapshot.connection!;
          final client = DshNativeGatewayClient(
            origin: Uri.parse(connection.session.origin),
            bootstrapPath: connection.session.path,
          );
          try {
            final hello = await tester.runAsync(client.initialize);
            expect(hello!.contractSupported, true);
            final sessions = await tester.runAsync(client.listSessions);
            expect(
              sessions,
              isNotEmpty,
              reason: 'A real Desktop journal is required',
            );
            final frame = await tester.runAsync(
              () => client
                  .follow(sessions!.first.sessionId)
                  .first
                  .timeout(const Duration(seconds: 30)),
            );
            expect(frame, isA<DshSnapshotFrame>());
            milestones.add(
              'Desktop real SSE snapshot and consumer cancellation ${cycle + 1}',
            );
            final negotiation = await tester.runAsync(
              () => client.negotiate(DshNativeCapabilities.standard()),
            );
            expect(negotiation, isNotNull);
            if (cycle == 2) {
              final apps = await tester.runAsync(
                () => loadPairedMcpApps(
                  origin: Uri.parse(connection.session.origin),
                  grant: connection.grantRef,
                  scope: () =>
                      host
                          .authenticationPlugin
                          .authentication
                          .snapshot
                          .identity
                          ?.subject ??
                      '',
                  sessionCurrent: () =>
                      paired.controller.snapshot.connection?.grantRef ==
                      connection.grantRef,
                ),
              );
              expect(
                apps,
                isNotEmpty,
                reason:
                    'At least one delegated Desktop MCP plugin is required to verify the cross-plugin protocol',
              );
              for (final app in apps ?? <RemoteMcpApp>[]) {
                try {
                  final failure = await tester.runAsync(() async {
                    try {
                      final tools = await app.request('tools/list', {});
                      return tools['tools'] is List
                          ? null
                          : 'INVALID_MCP_TOOLS_RESULT';
                    } on HttpException catch (error) {
                      return RegExp(
                            r'^PAIRED_APP_HTTP_\d{3}$',
                          ).hasMatch(error.message)
                          ? error.message
                          : 'MCP_HTTP_FAILURE';
                    } on Object {
                      return 'MCP_REQUEST_FAILURE';
                    }
                  });
                  if (failure == null) {
                    milestones.add(
                      'Desktop delegated plugin standard MCP tools/list',
                    );
                  } else {
                    final label =
                        {
                          'io.openmuse.muse-ci',
                          'io.openmuse.repository-review',
                        }.contains(app.id)
                        ? app.id
                        : 'other-installed-app';
                    pluginFailures.add('$label:$failure');
                    milestones.add(
                      'Desktop delegated plugin unavailable: $label:$failure',
                    );
                  }
                } finally {
                  await tester.runAsync(app.closeSession);
                }
              }
            }
            if (cycle == 2 && linkedPage == null) {
              final resourceSessions = sessions!
                  .where(
                    (summary) =>
                        preferredSessionId == null ||
                        summary.sessionId == preferredSessionId,
                  )
                  .take(20);
              if (preferredSessionId != null && resourceSessions.isNotEmpty) {
                milestones.add('existing Desktop resource journal selected');
              }
              for (final summary in resourceSessions) {
                // Keep the observed paginated-history timeout as a separate
                // failed case. This case verifies the live SSE/resource route.
                final snapshot = await tester.runAsync(
                  () => client
                      .follow(summary.sessionId)
                      .first
                      .timeout(const Duration(seconds: 30)),
                );
                expect(snapshot, isA<DshSnapshotFrame>());
                final page = snapshot! as DshSnapshotFrame;
                for (final event in page.records.where(
                  (e) => e.type == 'assistant/message',
                )) {
                  final message = event.data['message'];
                  final blocks = message is Map ? message['content'] : null;
                  if (blocks is! List) continue;
                  for (final block in blocks.whereType<Map>()) {
                    if (block['type'] != 'text' || block['text'] is! String) {
                      continue;
                    }
                    final matches = RegExp(
                      r'\[[^\]]+\]\(([^ )]+)\)',
                    ).allMatches(block['text'] as String);
                    for (final match in matches) {
                      final target = match.group(1)!;
                      if (preferredTarget != null &&
                          target != preferredTarget) {
                        continue;
                      }
                      final uri = Uri.tryParse(target);
                      if (uri != null &&
                          (!uri.hasScheme ||
                              {'file', 'dsh-resource'}.contains(uri.scheme))) {
                        linkedPage = page;
                        link = target;
                        linkedSession = summary.sessionId;
                        break;
                      }
                    }
                    if (link != null) break;
                  }
                  if (link != null) break;
                }
                if (link != null) break;
              }
            }
            milestones.add(
              'Desktop Native API and plugin negotiation reconnect ${cycle + 1}',
            );
          } finally {
            client.close();
          }
          paired.controller.disconnect();
          await tester.pump();
        }
        if (link != null) {
          expect(
            await tester.runAsync(
              () => paired.controller.connectDevice(device, force: true),
            ),
            true,
          );
          break;
        }
      }
      expect(
        link,
        isNotNull,
        reason:
            'A real Desktop conversation containing the requested resource link is required',
      );
      await until(
        tester,
        () => find.byType(WorkBuddyShell).evaluate().isNotEmpty,
        'real WorkBuddy shell',
      );
      WorkBuddyShell shell() =>
          tester.widget<WorkBuddyShell>(find.byType(WorkBuddyShell));
      await until(
        tester,
        () =>
            shell().resources?.hub.providers.any(
              (p) => p.source.locatorOwner == 'dsh' && p.available,
            ) ==
            true,
        'Desktop DSH resource source registered',
      );
      expect(
        link,
        isNotNull,
        reason:
            'A real Desktop conversation containing a resource link is required',
      );
      final renderer = await tester.runAsync(() => DshWebRenderer.select(null));
      final changes = StreamController<void>.broadcast();
      addTearDown(changes.close);
      WebViewController? web;
      var opened = false;
      final page = linkedPage!;
      final center = shell().resources!;
      final root = Navigator.of(tester.element(find.byType(WorkBuddyShell)));
      unawaited(
        root.push<void>(
          MaterialPageRoute(
            builder: (context) => Scaffold(
              body: DshConversationWebSurface(
                renderer: renderer!,
                projection: (_) => {
                  'cursor': page.cursor,
                  'events': [
                    for (final e in page.records.where(
                      (e) => {
                        'user/message',
                        'assistant/message',
                        'tool/call',
                        'tool/result',
                        'turn/start',
                        'turn/end',
                        'step/start',
                        'step/end',
                      }.contains(e.type),
                    ))
                      e.raw,
                  ],
                  'live': [],
                  'optimistic': [],
                  'running': false,
                  'hasMore': false,
                },
                changes: changes.stream,
                loadOlder: () async {},
                isCurrent: () => context.mounted,
                onFallback: () =>
                    fail('Unexpected resource transcript fallback'),
                onControllerReady: (c) => web = c,
                openLink: (target) async {
                  opened = await openResourceLocator(
                    context,
                    center.controller,
                    ResourceLocator(
                      owner: 'dsh',
                      kind: 'path',
                      target: target,
                      context: {'sessionId': linkedSession!},
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );
      await until(
        tester,
        () => web != null,
        'live conversation WebView mounted',
      );
      final encodedTarget = Uri.encodeComponent(link!);
      final selectorScript =
          'Array.from(document.querySelectorAll("[data-resource]")).find((a)=>a.dataset.resource===${jsonEncode(encodedTarget)})';
      var linkReady = false;
      for (var i = 0; i < 100 && !linkReady; i++) {
        final value = await tester.runAsync(
          () => web!.runJavaScriptReturningResult('Boolean($selectorScript)'),
        );
        linkReady = value == true || value.toString() == 'true';
        if (!linkReady) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await tester.pump();
        }
      }
      expect(linkReady, true, reason: 'the selected real resource is painted');
      await tester.runAsync(
        () => web!.runJavaScript('($selectorScript).click()'),
      );
      await until(
        tester,
        () => find
            .byKey(const ValueKey('resource-editor-title'))
            .evaluate()
            .isNotEmpty,
        'real conversation click opens Host resource viewer',
      );
      await tester.pageBack();
      await tester.pump();
      await until(
        tester,
        () => opened,
        'resource route returned to same Web conversation',
      );
      milestones.add(
        'real journal → Web bridge → Desktop resource owner → plugin viewer → same conversation',
      );
      expect(
        pluginFailures,
        isEmpty,
        reason:
            'All advertised Desktop MCP plugins must answer standard tools/list',
      );
    },
  );
}
