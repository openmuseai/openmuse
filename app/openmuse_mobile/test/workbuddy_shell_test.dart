import 'package:openmuse_mobile/workbuddy/rejected_prompt_store.dart';
import 'package:openmuse_mobile/workbuddy/workbuddy_workspace_picker.dart';
import 'support/localized_test_app.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:muse_speech_contract/muse_speech_contract.dart';
import 'package:openmuse_auth_gotrue/openmuse_auth_gotrue.dart';
import 'package:openmuse_mobile/workbuddy/workbuddy_controller.dart';
import 'package:openmuse_mobile/workbuddy/workbuddy_models.dart';
import 'package:openmuse_mobile/workbuddy/workbuddy_shell.dart';
import 'package:openmuse_mobile/workbuddy/workbuddy_theme.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:openmuse_remote_agent/openmuse_remote_agent.dart';
import 'package:openmuse_mobile_plugin_market/openmuse_mobile_plugin_market.dart';
import 'package:openmuse_mobile_plugin_runtime/openmuse_mobile_plugin_runtime.dart';
import 'package:openmuse_workspace_paired/openmuse_workspace_paired.dart';

void main() {
  testWidgets(
    'runtime deny hides Tasks and blocks restored entry and new sends',
    (tester) async {
      final c = WorkBuddyController()..setTasksEnabled(false);
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        c.dispose();
      });
      await tester.pumpWidget(
        localizedTestApp(
          theme: workBuddyTheme(),
          home: WorkBuddyShell(controller: c),
        ),
      );
      await tester.pumpAndSettle();
      c.startNewTask();
      c.openTaskById('old');
      await c.selectTab(WbTab.tasks);
      await tester.pumpAndSettle();
      expect(c.tab, WbTab.home);
      expect(c.openTaskId, isNull);
      expect(() => c.send('blocked'), throwsStateError);
      expect(find.byKey(const ValueKey('wb-send')), findsNothing);
      c.setTasksEnabled(true);
      await c.selectTab(WbTab.tasks);
      await tester.pumpAndSettle();
      expect(c.tab, WbTab.tasks);
      c.setTasksEnabled(false);
      await tester.pumpAndSettle();
      expect(c.tab, WbTab.home);
      expect(find.byKey(const ValueKey('wb-send')), findsNothing);
    },
  );
  test(
    'rejected text stays in the same account, service, workspace and task',
    () async {
      final storage = _MemoryValues();
      SecureRejectedPromptStore scoped(String subject, String domain) =>
          SecureRejectedPromptStore(storage, Uri.https(domain), subject);
      final a = scoped('one', 'agent.example.test');
      await a.write('w', 't', (text: 'recover me', cursor: 5));
      expect((await a.read('w', 't'))?.text, 'recover me');
      expect(await a.read('w', 'other'), isNull);
      expect(await a.read('other', 't'), isNull);
      expect(await scoped('two', 'agent.example.test').read('w', 't'), isNull);
      expect(await scoped('one', 'other.example.test').read('w', 't'), isNull);
      await a.write('w', 't', null);
      expect(storage.values, isEmpty);
    },
  );

  TestWidgetsFlutterBinding.ensureInitialized();

  for (final savedDesktop in [false, true]) {
    testWidgets('signed-in routing with cloud and savedDesktop=$savedDesktop', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = WorkBuddyController();
      final auth = _SignedInAuth();
      final store = _MemoryValues();
      if (savedDesktop) {
        await store.write(
          'openmuse.mobile.desktop.local.${base64Url.encode(utf8.encode('user-1'))}',
          jsonEncode({'kind': 'desktop', 'deviceRef': 'desktop-1'}),
        );
      }
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
        auth.dispose();
      });
      final writes = <String>[];
      final client = MockClient((request) async {
        if (request.method != 'GET') {
          writes.add(request.url.path);
          expect(request.method, 'POST');
          expect(jsonDecode(request.body), {'workspaceId': 'one'});
          return http.Response(jsonEncode({'id': 'cloud-task'}), 200);
        }
        final body = request.url.path.endsWith('/workspaces')
            ? {
                'recipient': 'QA model',
                'workspaces': [
                  {'id': 'one', 'title': 'Cloud workspace'},
                ],
              }
            : {'tasks': []};
        return http.Response(jsonEncode(body), 200);
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(
          localizedTestApp(
            theme: workBuddyTheme(),
            home: WorkBuddyShell(
              controller: controller,
              authentication: auth,
              deviceSelectionStore: store,
              remoteAgentEndpoint: RemoteAgentEndpoint(
                Uri.parse('https://cloud.example.test'),
                ({bool forceRefresh = false}) async => 'fixture-token',
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        auth.refreshSession();
        await tester.pumpAndSettle();
        if (savedDesktop) {
          expect(controller.selectedDeviceId, 'paired.desktop-1');
          return;
        }
        expect(controller.selectedDeviceId, kCloudDeviceId);
        expect(controller.selectedWorkspaceId, 'cloud.one');
        expect(controller.hasDeviceChoice, isFalse);
        expect(
          store.values.keys.where(
            (k) => k.startsWith('openmuse.mobile.desktop.'),
          ),
          isEmpty,
        );
        final composer = find.byKey(const ValueKey('wb-composer'));
        await tester.enterText(composer, 'cloud draft');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('wb-send')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(
          find.byKey(const ValueKey('remote-agent-consent')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('wb-bind-desktop')), findsNothing);
        expect(writes, isEmpty);
        Navigator.of(tester.element(find.byType(AlertDialog))).pop(false);
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(composer).controller!.text,
          'cloud draft',
        );
        await tester.tap(find.byKey(const ValueKey('wb-send')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.byType(SnackBar), findsNothing);
        expect(find.text('AI 分享已关闭'), findsOneWidget);
        expect(find.textContaining('未发送'), findsNothing);
        await tester.tap(find.text('去开启'));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('wb-run-settings')), findsOneWidget);
        final toggle = find.byKey(const ValueKey('ai-sharing-control'));
        final device = find.byKey(const ValueKey('wb-pick-device'));
        expect(
          tester.getTopLeft(toggle).dy,
          greaterThan(tester.getBottomLeft(device).dy),
        );
        expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
        expect(find.byType(AlertDialog), findsNothing);
        expect(writes, isEmpty);
        expect(
          tester.widget<TextField>(composer).controller!.text,
          'cloud draft',
        );
      }, () => client);
    });
  }

  testWidgets('cloud polling pauses on other tabs and catches up on return', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = WorkBuddyController()..selectDevice(kCloudDeviceId);
    final auth = _SignedInAuth();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      auth.dispose();
    });
    var taskReads = 0;
    var completedElsewhere = false;
    final client = MockClient((request) async {
      expect(request.method, 'GET');
      final path = request.url.path.replaceFirst(
        '/api/openmuse/remote-agent/v1',
        '',
      );
      final task = {
        'id': 'stored-task',
        'workspaceId': 'shared-workspace',
        'title': 'Shared task',
        'active': false,
      };
      final Object body = switch (path) {
        '/workspaces' => {
          'recipient': 'fixture',
          'workspaces': [
            {'id': 'shared-workspace', 'title': 'Shared workspace'},
          ],
        },
        '/tasks' => {
          'tasks': [task],
        },
        '/tasks/stored-task' => {
          ...task,
          'activeLeaseRef': null,
          'events': [
            {
              'seq': 1,
              'method': 'assistant.text',
              'params': {'text': 'Earlier cloud reply'},
            },
            {'seq': 2, 'method': 'session.idle', 'params': <String, Object?>{}},
            if (completedElsewhere) ...[
              {
                'seq': 3,
                'method': 'assistant.text',
                'params': {'text': 'Completed on another device'},
              },
              {
                'seq': 4,
                'method': 'session.idle',
                'params': <String, Object?>{},
              },
            ],
          ],
        },
        _ => throw StateError('Unexpected request $path'),
      };
      if (path == '/tasks/stored-task') taskReads++;
      return http.Response(jsonEncode(body), 200);
    });
    await http.runWithClient(() async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(
        localizedTestApp(
          theme: workBuddyTheme(),
          home: WorkBuddyShell(
            controller: controller,
            authentication: auth,
            remoteAgentEndpoint: RemoteAgentEndpoint(
              Uri.parse('https://cloud.example.test'),
              ({bool forceRefresh = false}) async => 'fixture-token',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Earlier cloud reply'), findsOneWidget);
      final composer = find.byKey(const ValueKey('wb-composer'));
      await tester.showKeyboard(composer);
      final editing = TextEditingValue(
        text: '${'a' * 4100}ni',
        selection: const TextSelection.collapsed(offset: 4102),
        composing: const TextRange(start: 4100, end: 4102),
      );
      tester.testTextInput.updateEditingValue(editing);
      await tester.pump();
      final beforeRefresh = taskReads;
      auth.refreshSession();
      await tester.pumpAndSettle();
      final field = tester.widget<EditableText>(
        find.descendant(of: composer, matching: find.byType(EditableText)),
      );
      expect(field.focusNode.hasFocus, isTrue);
      expect(field.controller.value, editing);
      expect(taskReads, beforeRefresh);
      await tester.enterText(composer, 'Keep my mobile draft');
      await tester.tap(find.byKey(const ValueKey('wb-tab-我的')));
      await tester.pumpAndSettle();
      final hiddenReads = taskReads;
      completedElsewhere = true;
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(taskReads, hiddenReads);

      await tester.tap(find.byKey(const ValueKey('wb-tab-任务')));
      await tester.pumpAndSettle();
      expect(taskReads, greaterThan(hiddenReads));
      expect(find.text('Completed on another device'), findsOneWidget);
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('wb-composer')))
            .controller!
            .text,
        'Keep my mobile draft',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      final disposedReads = taskReads;
      await tester.pump(const Duration(seconds: 6));
      expect(taskReads, disposedReads);
    }, () => client);
  });

  testWidgets(
    '发现 tab opens the light plugin market inside the shell',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final directory = Directory.systemTemp.createTempSync('market-tab-test-');
      final store = MobilePluginStore(directory);
      final controller = WorkBuddyController();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
        directory.deleteSync(recursive: true);
      });
      await tester.pumpWidget(
        localizedTestApp(
          theme: workBuddyTheme(),
          home: WorkBuddyShell(
            controller: controller,
            mobileMarketPlugin: OpenMuseMobilePluginMarket(store),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('wb-tab-应用')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('apps-section-discover')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('mobile-market-search')),
        findsOneWidget,
      );
      expect(find.text('编辑推荐'), findsOneWidget);
      expect(find.text('定时任务'), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'landing shell never manufactures Desktop workspaces or replies',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = WorkBuddyController();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      });
      await tester.pumpWidget(
        localizedTestApp(
          theme: workBuddyTheme(),
          home: WorkBuddyShell(controller: controller),
        ),
      );
      await tester.pump();

      expect(find.text('OpenMuse，\n帮你一起完成。'), findsOneWidget);
      expect(find.byKey(const ValueKey('wb-cloud-developing')), findsNothing);
      expect(find.text('OpenMuse'), findsOneWidget);
      expect(find.text('云端'), findsWidgets);
      expect(find.text('任务'), findsWidgets);
      expect(find.byKey(const ValueKey('wb-tab-应用')), findsNothing);
      expect(find.byKey(const ValueKey('wb-tab-发现')), findsNothing);
      expect(find.text('我的'), findsOneWidget);
      expect(find.text('发消息'), findsOneWidget);
      await tester.tap(find.text('整理文档重点'));
      await tester.pumpAndSettle();
      expect(find.text('帮我整理这份文档的重点'), findsOneWidget);
      expect(controller.openTask, isNull);
      await tester.tap(find.text('分析一份表格'));
      await tester.pumpAndSettle();
      expect(find.text('帮我整理这份文档的重点'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('wb-composer')), '');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('wb-device-workspace')));
      await tester.pumpAndSettle();
      expect(find.text('任务运行设置'), findsOneWidget);
      expect(find.text('设备'), findsOneWidget);
      expect(find.byKey(const ValueKey('wb-pick-workspace')), findsNothing);
      expect(find.byKey(const ValueKey('wb-pick-permission')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('wb-run-settings-close')));
      await tester.pumpAndSettle();
      expect(find.text('OpenMuse，\n帮你一起完成。'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('wb-menu')));
      await tester.pumpAndSettle();
      expect(find.text('新建任务'), findsOneWidget);
      expect(find.textContaining('任务 ('), findsNothing);
      expect(find.text('开发中'), findsNothing);
      expect(find.text('撰写俄乌战争背景与最新情况'), findsNothing);
      expect(find.text('制作大模型架构PPT'), findsNothing);
      expect(find.text('再分析一下它的结构'), findsNothing);
      expect(find.text('助理'), findsNothing);
      expect(find.text('远程工作台'), findsNothing);
      expect(find.text('最近任务'), findsOneWidget);
      expect(find.text('未登录'), findsNothing);
      expect(find.text('点击登录'), findsNothing);
      expect(find.text('切尔西的匕首'), findsNothing);
      expect(find.text('体验版'), findsNothing);
      expect(find.text('471.57'), findsNothing);

      controller.closeDrawer();
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('wb-composer')),
        '看一下 README',
      );
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pumpAndSettle();
      expect(find.textContaining('请先连接 Desktop'), findsWidgets);
      expect(controller.tasks, isEmpty);
      expect(find.widgetWithText(SnackBarAction, '如何连接电脑'), findsOneWidget);
      await tester.tap(find.widgetWithText(SnackBarAction, '如何连接电脑'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('连接电脑运行任务'), findsOneWidget);
      expect(
        find.textContaining('保持电脑和 Desktop 应用运行', findRichText: true),
        findsOneWidget,
      );
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('wb-composer')))
            .controller!
            .text,
        '看一下 README',
      );
    },
  );

  testWidgets('home stays within the viewport when the keyboard is open', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    final controller = WorkBuddyController();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    });

    await tester.pumpWidget(
      localizedTestApp(
        theme: workBuddyTheme(),
        home: WorkBuddyShell(controller: controller),
      ),
    );
    await tester.showKeyboard(find.byKey(const ValueKey('wb-composer')));
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(
      tester.getBottomLeft(find.byKey(const ValueKey('wb-mascot'))).dy,
      lessThanOrEqualTo(
        tester.getTopLeft(find.byKey(const ValueKey('wb-composer'))).dy,
      ),
    );
  });

  testWidgets('workspace chooser scrolls instead of overflowing', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = WorkBuddyController();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    });
    const deviceId = 'paired.desktop';
    controller.upsertDevice(
      const WbDevice(id: deviceId, name: 'Desktop', kind: WbDeviceKind.local),
    );
    controller.selectDevice(deviceId);
    controller.replacePairedCatalog(
      deviceId: deviceId,
      workspaces: [
        for (var index = 0; index < 8; index++)
          WbWorkspace(
            id: 'dsh.workspace.$index',
            name: 'Workspace $index',
            deviceId: deviceId,
          ),
      ],
      sessions: const [],
    );

    await tester.pumpWidget(
      localizedTestApp(
        theme: workBuddyTheme(),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              key: const ValueKey('open-workspaces'),
              child: const Text('Workspaces'),
              onPressed: () async {
                final selected = await showModalBottomSheet<String>(
                  context: context,
                  builder: (_) => WorkBuddyWorkspacePicker(
                    workspaces: controller.workspacesFor(deviceId),
                    selected: controller.selectedWorkspaceId,
                  ),
                );
                if (selected != null) controller.selectWorkspace(selected);
              },
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('open-workspaces')));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(
      find.text('Workspace 7'),
      150,
      scrollable: find.byType(Scrollable).last,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Workspace 7'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Workspace 7'));
    await tester.pumpAndSettle();
    expect(controller.selectedWorkspaceId, 'dsh.workspace.7');
  });

  testWidgets('My tab login opens the sign-in screen', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = WorkBuddyController();
    final authentication = _SignedOutAuth();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      authentication.dispose();
    });
    await tester.pumpWidget(
      localizedTestApp(
        theme: workBuddyTheme(),
        home: WorkBuddyShell(
          controller: controller,
          authentication: authentication,
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('wb-tab-我的')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('my-account')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('my-account')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('auth.start-email')), findsOneWidget);
    expect(find.byKey(const ValueKey('auth.email')), findsNothing);

    authentication.authenticate();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('auth.email')), findsNothing);
    expect(find.byKey(const ValueKey('wb-tab-我的')), findsOneWidget);
  });

  testWidgets('switching accounts cannot restore another account draft', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = WorkBuddyController();
    final authentication = _SignedOutAuth()..authenticate();
    void restoreLocation() {
      controller.upsertDevice(
        const WbDevice(
          id: 'paired.shared',
          name: 'Desktop',
          kind: WbDeviceKind.local,
        ),
      );
      controller.replacePairedCatalog(
        deviceId: 'paired.shared',
        workspaces: const [
          WbWorkspace(
            id: 'same.workspace',
            name: 'Workspace',
            deviceId: 'paired.shared',
          ),
        ],
        sessions: const [],
      );
      controller.selectDevice('paired.shared');
      controller.selectWorkspace('same.workspace');
    }

    restoreLocation();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      authentication.dispose();
    });
    await tester.pumpWidget(
      localizedTestApp(
        home: WorkBuddyShell(
          controller: controller,
          authentication: authentication,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('wb-composer')),
      'private account A draft',
    );
    authentication.authenticate(subject: 'account-b');
    await tester.pumpAndSettle();
    restoreLocation();
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(
      find.byKey(const ValueKey('wb-composer')),
    );
    expect(field.controller!.text, isEmpty);
    expect(find.text('private account A draft'), findsNothing);
  });

  for (final scenario in ['restore', 'clear', 'interactive', 'covered']) {
    testWidgets('Desktop offer respects auth and task state: $scenario', (
      tester,
    ) async {
      final auth = _SignedOutAuth();
      final c = WorkBuddyController();
      final directory = AccountDeviceDirectoryController(
        authentication: auth,
        client: AccountDeviceDirectoryClient(
          cloudOrigin: Uri.https('example.invalid'),
          accessToken: () async => null,
        ),
        registration: () => throw StateError('No registrations in this test'),
      );
      final paired = PairedDesktopMobileController.discovered(
        directory: directory,
        accessToken: () async => null,
        requesterDeviceRef: 'test',
        allowInsecureLoopback: false,
        allowInsecurePrivateNetworkForTesting: false,
      );
      final enabled = ValueNotifier(true);
      final nav = GlobalKey<NavigatorState>();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        enabled.dispose();
        paired.dispose();
        directory.dispose();
        c.dispose();
        auth.dispose();
      });
      if (scenario == 'restore' || scenario == 'clear') auth.authenticate();
      await tester.pumpWidget(
        localizedTestApp(
          navigatorKey: nav,
          theme: workBuddyTheme(),
          home: ValueListenableBuilder<bool>(
            valueListenable: enabled,
            builder: (_, active, child) => WorkBuddyShell(
              key: ValueKey(active),
              controller: c,
              authentication: auth,
              pairedDesktop: active && scenario == 'clear' ? null : paired,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      if (scenario == 'clear' || scenario == 'covered') {
        unawaited(
          nav.currentState!.push<void>(
            MaterialPageRoute(
              builder: (_) => const Scaffold(body: Text('Online parameters')),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }
      if (scenario == 'clear') {
        c.setTasksEnabled(false);
        enabled.value = false;
      }
      if (scenario == 'interactive' || scenario == 'covered') {
        auth.authenticate();
      }
      // Keep the overlying route active across keyboard and scroll frames.
      for (int i = 0; i < 30; i++) {
        tester.binding.scheduleFrame();
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pumpAndSettle();
      expect(
        find.byType(BottomSheet),
        scenario == 'interactive' ? findsOneWidget : findsNothing,
      );
      if (scenario == 'clear' || scenario == 'covered') {
        expect(find.text('Online parameters'), findsOneWidget);
        expect(nav.currentState!.canPop(), isTrue);
      }
    });
  }

  testWidgets('restored account does not reopen Desktop binding', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = WorkBuddyController();
    final authentication = _SignedInAuth();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      authentication.dispose();
    });
    const deviceId = 'paired.desktop';
    controller.upsertDevice(
      const WbDevice(id: deviceId, name: 'Desktop', kind: WbDeviceKind.local),
    );
    controller.selectDevice(deviceId);
    controller.replacePairedCatalog(
      deviceId: deviceId,
      workspaces: const [
        WbWorkspace(
          id: 'dsh.workspace.client',
          name: 'Muse-Client',
          deviceId: deviceId,
        ),
      ],
      sessions: const [
        WbTask(
          id: 'dsh.session.one',
          title: 'OpenMuse 应用改名与重建',
          workspaceId: 'dsh.workspace.client',
          deviceId: deviceId,
          status: WbTaskStatus.completed,
          messages: [],
        ),
      ],
    );

    await tester.pumpWidget(
      localizedTestApp(
        theme: workBuddyTheme(),
        home: WorkBuddyShell(
          controller: controller,
          authentication: authentication,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('wb-bind-desktop')), findsNothing);

    expect(find.byKey(const ValueKey('wb-cloud-developing')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('wb-menu')));
    await tester.pumpAndSettle();
    expect(find.textContaining('任务 ('), findsNothing);
    expect(find.text('Muse-Client'), findsWidgets);
    expect(find.text('OpenMuse 应用改名与重建'), findsNothing);
  });

  testWidgets('reopen keeps the last bound desktop and skips the bind sheet', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = WorkBuddyController();
    final authentication = _SignedInAuth();
    final store = _MemoryValues();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      authentication.dispose();
    });
    await store.write(
      'openmuse.mobile.desktop.local.${base64Url.encode(utf8.encode('user-1'))}',
      jsonEncode({
        'kind': 'desktop',
        'deviceRef': 'desktop-1',
        'workspaceId': 'dsh.workspace.client',
      }),
    );

    await tester.pumpWidget(
      localizedTestApp(
        theme: workBuddyTheme(),
        home: WorkBuddyShell(
          controller: controller,
          authentication: authentication,
          deviceSelectionStore: store,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(controller.selectedDeviceId, 'paired.desktop-1');
    expect(find.byKey(const ValueKey('wb-bind-desktop')), findsNothing);
    expect(find.byKey(const ValueKey('wb-cloud-developing')), findsNothing);
    expect(find.text('Desktop'), findsWidgets);
    expect(find.text('云端'), findsNothing);
  });

  testWidgets(
    'selected Desktop without a grant keeps the draft and shows disconnected',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = WorkBuddyController();
      final authentication = _SignedInAuth();
      final store = _MemoryValues();
      await store.write(
        'openmuse.mobile.desktop.local.${base64Url.encode(utf8.encode('user-1'))}',
        jsonEncode({'kind': 'desktop', 'deviceRef': 'desktop-1'}),
      );
      final directory = AccountDeviceDirectoryController(
        authentication: authentication,
        client: AccountDeviceDirectoryClient(
          cloudOrigin: Uri.parse('http://127.0.0.1:1'),
          accessToken: authentication.accessToken,
          allowInsecureLoopback: true,
        ),
        registration: () => const AccountDeviceRegistration(
          deviceRef: 'mobile-1',
          displayName: 'Phone',
          platform: 'android',
          kind: AccountDeviceKind.mobile,
        ),
      );
      final paired = PairedDesktopMobileController.discovered(
        directory: directory,
        accessToken: authentication.accessToken,
        requesterDeviceRef: 'mobile-1',
        allowInsecureLoopback: true,
        allowInsecurePrivateNetworkForTesting: false,
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 9));
        paired.dispose();
        directory.dispose();
        controller.dispose();
        authentication.dispose();
      });

      await tester.pumpWidget(
        localizedTestApp(
          theme: workBuddyTheme(),
          home: WorkBuddyShell(
            controller: controller,
            authentication: authentication,
            pairedDesktop: paired,
            deviceSelectionStore: store,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(controller.selectedDeviceId, 'paired.desktop-1');
      expect(find.text('Desktop 未连接'), findsOneWidget);

      await tester.enterText(find.byKey(const ValueKey('wb-composer')), '你好');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pump(const Duration(seconds: 13));
      expect(find.text('你好'), findsOneWidget);
      expect(find.textContaining('消息已保留'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 20));
    },
  );

  testWidgets(
    'task run settings group Desktop controls and show a single checked device',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = WorkBuddyController();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      });
      controller.upsertDevice(
        const WbDevice(
          id: 'paired.current',
          name: 'DESKTOP-FBRL8RL',
          kind: WbDeviceKind.local,
        ),
      );
      controller.upsertDevice(
        const WbDevice(
          id: 'paired.other',
          name: 'Office-Desktop',
          kind: WbDeviceKind.local,
        ),
      );
      controller.upsertDevice(
        const WbDevice(
          id: 'paired.offline',
          name: 'AlexixideMacBook-Pro.local',
          kind: WbDeviceKind.local,
          online: false,
        ),
      );
      controller.selectDevice('paired.current');

      await tester.pumpWidget(
        localizedTestApp(
          theme: workBuddyTheme(),
          home: WorkBuddyShell(controller: controller),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('wb-device-workspace')));
      await tester.pumpAndSettle();
      final deviceRow = find.byKey(const ValueKey('wb-pick-device'));
      final workspaceRow = find.byKey(const ValueKey('wb-pick-workspace'));
      final permissionRow = find.byKey(const ValueKey('wb-pick-permission'));
      expect(tester.getSize(deviceRow), const Size(350, 60));
      expect(
        tester.getTopLeft(workspaceRow).dy - tester.getBottomLeft(deviceRow).dy,
        24,
      );
      expect(
        tester.getTopLeft(permissionRow).dy -
            tester.getBottomLeft(workspaceRow).dy,
        1,
      );
      expect(find.text('默认权限'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('wb-pick-device')));
      await tester.pumpAndSettle();

      // An unconfigured Cloud service must not be offered as a device.
      expect(find.byKey(const ValueKey('cloud-device-choice')), findsNothing);
      expect(find.text('在线'), findsNothing);
      expect(find.text('Your computer'), findsNothing);
      expect(find.text('本地电脑'), findsNothing);
      expect(find.byKey(const ValueKey('wb-run-settings')), findsNothing);
      expect(find.byKey(const ValueKey('wb-selected-device')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('wb-device-select-paired.current')),
          matching: find.byKey(const ValueKey('wb-selected-device')),
        ),
        findsOneWidget,
      );
      expect(find.text('离线'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('wb-device-select-paired.offline')),
      );
      await tester.pumpAndSettle();
      expect(controller.selectedDeviceId, 'paired.current');
      await tester.tap(
        find.byKey(const ValueKey('wb-device-select-paired.other')),
      );
      await tester.pumpAndSettle();
      expect(controller.selectedDeviceId, 'paired.other');
    },
  );

  testWidgets(
    'speech partials replace one draft segment and final stays editable',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = WorkBuddyController();
      final speech = _FakeSpeechRecognition();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await speech.dispose();
        controller.dispose();
      });

      await tester.pumpWidget(
        localizedTestApp(
          theme: workBuddyTheme(),
          home: WorkBuddyShell(
            controller: controller,
            speechRecognition: speech,
            debugSpeechSource: const SpeechFileSource('/trusted/test.wav'),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      speech.emit(SpeechEventKind.partial, '今天天气');
      await tester.pump();
      speech.emit(SpeechEventKind.partial, '今天天气很好');
      await tester.pump();
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('wb-composer')))
            .controller!
            .text,
        '今天天气很好',
      );

      speech.emit(SpeechEventKind.finalResult, '今天天气很好。');
      await tester.pump();
      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('wb-composer')),
      );
      expect(field.controller!.text, '今天天气很好。');
      expect(field.enabled, isTrue);
    },
  );

  testWidgets(
    'input mode toggle hides keyboard and voice hold shows cancellable waveform',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = WorkBuddyController();
      final speech = _FakeSpeechRecognition();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await speech.dispose();
        controller.dispose();
      });

      await tester.pumpWidget(
        localizedTestApp(
          theme: workBuddyTheme(),
          home: WorkBuddyShell(
            controller: controller,
            speechRecognition: speech,
          ),
        ),
      );
      await tester.pump();
      await tester.showKeyboard(find.byKey(const ValueKey('wb-composer')));
      expect(tester.testTextInput.isVisible, isTrue);

      await tester.tap(find.byKey(const ValueKey('wb-input-mode-toggle')));
      await tester.pump();
      expect(tester.testTextInput.isVisible, isFalse);
      expect(find.byKey(const ValueKey('wb-composer')), findsNothing);
      expect(find.byKey(const ValueKey('wb-voice-hold')), findsOneWidget);
      expect(find.text('按住说话'), findsOneWidget);

      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey('wb-voice-hold'))),
      );
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      expect(speech.openCalls, 1);
      expect(find.byKey(const ValueKey('wb-voice-overlay')), findsOneWidget);
      expect(find.byKey(const ValueKey('wb-voice-waveform')), findsOneWidget);

      await gesture.moveBy(const Offset(0, -100));
      await tester.pump();
      expect(find.text('松手取消'), findsOneWidget);
      await gesture.up();
      await tester.pump();
      expect(speech.cancelCalls, 1);
      expect(find.byKey(const ValueKey('wb-voice-overlay')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('wb-input-mode-toggle')));
      await tester.pump();
      expect(find.byKey(const ValueKey('wb-composer')), findsOneWidget);
    },
  );

  testWidgets(
    'voice result becomes visible and editable without opening keyboard',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = WorkBuddyController();
      final speech = _FakeSpeechRecognition();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await speech.dispose();
        controller.dispose();
      });

      await tester.pumpWidget(
        localizedTestApp(
          theme: workBuddyTheme(),
          home: WorkBuddyShell(
            controller: controller,
            speechRecognition: speech,
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('wb-input-mode-toggle')));
      await tester.pump();

      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey('wb-voice-hold'))),
      );
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      speech.emit(SpeechEventKind.partial, '今天天气');
      await tester.pump();
      expect(find.text('今天天气'), findsOneWidget);

      await gesture.up();
      await tester.pump();
      expect(find.text('正在完成识别…'), findsOneWidget);
      expect(speech.stopCalls, 1);
      speech.emit(SpeechEventKind.finalResult, '今天天气很好。');
      await tester.pump();

      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('wb-composer')),
      );
      expect(field.controller!.text, '今天天气很好。');
      expect(tester.testTextInput.isVisible, isFalse);
      expect(find.byKey(const ValueKey('wb-voice-overlay')), findsNothing);
    },
  );

  testWidgets(
    'leaving foreground cancels capture and ignores late transcripts',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = WorkBuddyController();
      final speech = _FakeSpeechRecognition(
        permission: SpeechPermissionState.granted,
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await speech.dispose();
        controller.dispose();
      });

      await tester.pumpWidget(
        localizedTestApp(
          theme: workBuddyTheme(),
          home: WorkBuddyShell(
            controller: controller,
            speechRecognition: speech,
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('wb-input-mode-toggle')));
      await tester.pump();

      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey('wb-voice-hold'))),
      );
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      expect(speech.openCalls, 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(speech.cancelCalls, 1);
      speech.emit(SpeechEventKind.finalResult, 'stale transcription');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(find.byKey(const ValueKey('wb-voice-overlay')), findsNothing);
      expect(find.text('stale transcription'), findsNothing);
      await gesture.up();
      await tester.pump();
      expect(speech.openCalls, 1);
    },
  );

  testWidgets('microphone purpose is shown before the system permission', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = WorkBuddyController();
    final speech = _FakeSpeechRecognition(
      permission: SpeechPermissionState.denied,
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await speech.dispose();
      controller.dispose();
    });

    await tester.pumpWidget(
      localizedTestApp(
        theme: workBuddyTheme(),
        home: WorkBuddyShell(controller: controller, speechRecognition: speech),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('wb-input-mode-toggle')));
    await tester.pump();

    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('wb-voice-hold'))),
    );
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    expect(find.byKey(const ValueKey('wb-microphone-purpose')), findsOneWidget);
    expect(speech.openCalls, 0);

    await tester.tap(find.byKey(const ValueKey('wb-microphone-continue')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(speech.permissionRequests, 1);
    expect(speech.openCalls, 0);
    await gesture.up();
    await tester.pump();
  });
}

final class _FakeSpeechRecognition implements SpeechRecognitionPort {
  _FakeSpeechRecognition({this.permission = SpeechPermissionState.granted});

  final _session = _FakeSpeechSession();
  final SpeechPermissionState permission;
  int _sequence = 0;
  int permissionRequests = 0;
  int openCalls = 0;
  int stopCalls = 0;
  int cancelCalls = 0;

  @override
  Future<SpeechSession> open(SpeechStartRequest request) async {
    openCalls += 1;
    return _session;
  }

  void emit(SpeechEventKind kind, String text) {
    _session.controller.add(
      SpeechEvent(
        session: _session.ref,
        sequence: _sequence++,
        kind: kind,
        phase: kind == SpeechEventKind.finalResult
            ? SpeechSessionPhase.completed
            : SpeechSessionPhase.recognizing,
        text: text,
      ),
    );
  }

  Future<void> dispose() => _session.controller.close();

  @override
  Future<void> cancel(SpeechSessionRef session) async {
    cancelCalls += 1;
    _session.controller.add(
      SpeechEvent(
        session: _session.ref,
        sequence: _sequence++,
        kind: SpeechEventKind.state,
        phase: SpeechSessionPhase.cancelled,
      ),
    );
  }

  @override
  Future<SpeechProbe> probe({bool requestPermission = false}) async {
    if (requestPermission) permissionRequests++;
    return SpeechProbe(
      permission: permission,
      localEngine: SpeechEngineAvailability.ready,
    );
  }

  @override
  Future<void> stop(SpeechSessionRef session) async {
    stopCalls += 1;
  }

  @override
  Future<void> updateContext(
    SpeechSessionRef session,
    SpeechContext context,
  ) async {}
}

final class _FakeSpeechSession implements SpeechSession {
  final controller = StreamController<SpeechEvent>.broadcast();

  @override
  final ref = const SpeechSessionRef('test-speech-session');

  @override
  Stream<SpeechEvent> get events => controller.stream;
}

final class _MemoryValues implements SecureValueStore {
  final values = <String, String>{};

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

final class _SignedInAuth extends ChangeNotifier
    implements OpenMuseAuthenticationController {
  void refreshSession() => notifyListeners();

  @override
  OpenMuseAuthenticationSnapshot get snapshot =>
      const OpenMuseAuthenticationSnapshot(
        phase: OpenMuseAuthenticationPhase.authenticated,
        identity: OpenMuseAuthenticatedIdentity(
          subject: 'user-1',
          email: 'test_user1@example.com',
        ),
      );

  @override
  Future<String?> accessToken({bool forceRefresh = false}) async => null;

  @override
  Future<void> restore() async {}

  @override
  Future<void> signInWithPassword(String email, String password) async {}

  @override
  Future<void> signOut() async {}
}

final class _SignedOutAuth extends ChangeNotifier
    implements OpenMuseAuthenticationController {
  OpenMuseAuthenticationSnapshot _snapshot =
      const OpenMuseAuthenticationSnapshot.signedOut();

  @override
  OpenMuseAuthenticationSnapshot get snapshot => _snapshot;

  void authenticate({String subject = 'user-1'}) {
    _snapshot = OpenMuseAuthenticationSnapshot(
      phase: OpenMuseAuthenticationPhase.authenticated,
      identity: OpenMuseAuthenticatedIdentity(
        subject: subject,
        email: 'test_user1@example.com',
      ),
    );
    notifyListeners();
  }

  @override
  Future<String?> accessToken({bool forceRefresh = false}) async => null;

  @override
  Future<void> restore() async {}

  @override
  Future<void> signInWithPassword(String email, String password) async {}

  @override
  Future<void> signOut() async {}
}
