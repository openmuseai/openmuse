import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_cloud_workspace_plugin/openmuse_cloud_workspace_plugin.dart';
import 'package:openmuse_mobile_cloud/openmuse_mobile_cloud.dart';
import 'package:openmuse_mobile_core/openmuse_mobile_core.dart'
    show CloudServiceException;
import 'package:openmuse_i18n/openmuse_i18n.dart';
import 'catalog_test_support.dart';
import 'workspace_catalog_ui_test.dart' show until, finish;

Finder key(String id) => find.byKey(ValueKey(id));
final s = OpenMuseStrings.forLocale('en');

class _Backend {
  _Backend(this.f) {
    f.intercept = handle;
  }
  final CatalogFixture f;
  String role = 'Member';
  bool removed = false;
  bool skipNameUpdate = false;
  final roots = <Map<String, dynamic>>[];
  final posts = <String>[];
  final opened = <String>[];
  final folder = <String, dynamic>{
    'view_id': catalogParent,
    'layout': 0,
    'name': 'Reviews',
    'is_space': true,
    'children': <Map<String, dynamic>>[
      {'view_id': catalogChild, 'name': 'Draft', 'layout': 0, 'children': []},
    ],
  };
  final locked = <String, dynamic>{
    'view_id': catalogSibling,
    'name': 'Locked',
    'layout': 0,
    'is_locked': true,
    'children': [],
  };
  List<Map<String, dynamic>> get children =>
      folder['children'] as List<Map<String, dynamic>>;
  Future<bool> handle(HttpRequest req) async {
    final path = req.uri.path, parts = req.uri.pathSegments;
    if (path == '/api/workspace') {
      await f.reply(req, [
        if (!removed)
          {
            'workspace_id': catalogWorkspace,
            'workspace_name': 'Product',
            'role': role,
          },
        {
          'workspace_id': catalogOtherWorkspace,
          'workspace_name': 'Brand studio with an exceptionally long name',
          'role': 'Guest',
        },
      ]);
    } else if (path.endsWith('/folder') || path.contains('/sharing/')) {
      final guest = path.contains(catalogOtherWorkspace);
      await f.reply(req, {
        'view_id': guest ? catalogOtherWorkspace : catalogWorkspace,
        'layout': 0,
        'children': [folder, if (!guest) locked, ...roots],
      });
    } else if (req.method == 'POST') {
      posts.add(parts.last);
      final text = await utf8.decoder.bind(req).join();
      final data = text.isEmpty ? {} : jsonDecode(text);
      if (parts.last == 'page-view' || parts.last == 'space') {
        final space = parts.last == 'space';
        if (space) {
          expect(data['space_permission'], 0);
        } else {
          expect(data['parent_view_id'], catalogParent);
        }
        (space ? roots : children).add({
          'is_space': space,
          'view_id': data['view_id'],
          'name': data['name'],
          'layout': 0,
          'children': [],
          'extra': {'font': 'original'},
        });
        await f.reply(req, {'view_id': data['view_id']});
      } else {
        final id = parts[parts.length - 2];
        final row = [
          folder,
          ...children,
          ...roots,
        ].singleWhere((e) => e['view_id'] == id);
        switch (parts.last) {
          case 'update-name':
            if (!skipNameUpdate) row['name'] = data['name'];
          case 'update-extra':
            row['extra'] = jsonDecode(data['extra']);
          case 'move-to-trash':
            children.remove(row);
            roots.remove(row);
          default:
            fail(path);
        }
        await f.reply(req, null);
      }
    } else {
      return false;
    }
    return true;
  }
}

Future<_Backend> setup(
  WidgetTester t, {
  double width = 360,
  double height = 740,
}) async {
  final previous = HttpOverrides.current;
  HttpOverrides.global = null;
  addTearDown(() => HttpOverrides.global = previous);
  t.view.physicalSize = Size(width, height);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  final f = (await t.runAsync(CatalogFixture.create))!;
  final b = _Backend(f);
  final controller = CloudWorkspacePluginController(
    authentication: f.auth,
    service: f.service,
    loadSessionPresence: false,
    onOpenDocument: (page) async => b.opened.add(page.viewId),
  );
  await t.runAsync(controller.activate);
  final refresh = ValueNotifier(0);
  addTearDown(() async {
    controller.dispose();
    refresh.dispose();
    await t.runAsync(f.close);
  });
  await t.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: MobileWorkspaceHome(
          controller: controller,
          refresh: refresh,
          onSignIn: () {},
          onManage: () {},
        ),
      ),
    ),
  );
  await until(t, () => find.text('Reviews').evaluate().isNotEmpty);
  return b;
}

Future<void> tap(WidgetTester t, Finder finder) async {
  await t.tap(finder);
  await t.pumpAndSettle();
}

void main() {
  test(
    'promoted guest root is read-only and nested parents remain strict',
    () async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previous);
      final f = await CatalogFixture.create();
      addTearDown(f.close);
      final b = _Backend(f);
      b.folder['parent_view_id'] = catalogRoot;
      final guest = await f.service.sharedTree(catalogOtherWorkspace);
      expect(guest.nodes[catalogParent]!.ancestors, [catalogOtherWorkspace]);
      expect(guest.nodes.values.every((n) => !n.writable), isTrue);
      await expectLater(
        f.service.sharedTree(catalogWorkspace),
        throwsA(isA<CloudServiceException>()),
      );
      b.children.single['parent_view_id'] = catalogRoot;
      await expectLater(
        f.service.sharedTree(catalogOtherWorkspace),
        throwsA(isA<CloudServiceException>()),
      );
      expect(b.posts, isEmpty);
    },
  );

  testWidgets(
    'removing membership with rename pending clears the workspace without writing',
    (t) async {
      final b = await setup(t);
      await t.longPress(find.text('Reviews'));
      await t.pumpAndSettle();
      await tap(t, find.text(s.resourcecenterRename()));
      await t.enterText(key('shared-name'), 'Denied');
      b.removed = true;
      await t.tap(key('shared-confirm'));
      await until(
        t,
        () =>
            b.f.seen.any((path) => path.contains('/sharing/')) &&
            find.text('Reviews').evaluate().isNotEmpty,
      );
      expect(find.text('Product'), findsNothing);
      expect(find.text(s.resourcecenterNew()), findsNothing);
      expect(b.posts, isEmpty);
      await finish(t, b.f);
    },
  );

  testWidgets(
    'picker, scoped search, locked rows and guests never expose writes',
    (t) async {
      final b = await setup(t, width: 320);
      expect(find.byIcon(Icons.more_horiz), findsNothing);
      await t.enterText(key('shared-search'), 'draf');
      await t.pump();
      expect(find.text('Draft'), findsOneWidget);
      expect(find.text('Locked'), findsNothing);
      await tap(t, find.text('Reviews'));
      expect(find.text('Draft'), findsNothing);
      expect(
        t.widget<TextField>(key('shared-search')).focusNode!.hasFocus,
        isFalse,
      );
      await tap(t, find.text('Reviews'));
      expect(find.text('Draft'), findsOneWidget);
      await t.enterText(key('shared-search'), '');
      await t.pump();
      await t.longPress(find.text('Locked'));
      await t.pumpAndSettle();
      expect(find.text(s.resourcecenterRename()), findsNothing);
      await t.tap(find.text(s.resourcecenterOpen()));
      await until(
        t,
        () =>
            b.opened.isNotEmpty &&
            find.byType(LinearProgressIndicator).evaluate().isEmpty,
      );
      expect(b.opened, [catalogSibling]);
      await tap(t, key('shared-picker'));
      final option = key('workspace-$catalogOtherWorkspace');
      expect(
        t.getTopLeft(option).dy,
        greaterThan(t.getBottomLeft(key('shared-picker')).dy),
      );
      await t.tap(option);
      await until(
        t,
        () =>
            b.f.seen.any((path) => path.contains('/sharing/')) &&
            find.text('Reviews').evaluate().isNotEmpty,
      );
      await t.pumpAndSettle();
      expect(find.text(s.resourcecenterNew()), findsNothing);
      await tap(t, find.text('Reviews'));
      expect(find.text('Draft'), findsOneWidget);
      await t.longPress(find.text('Reviews'));
      await t.pumpAndSettle();
      expect(find.text(s.resourcecenterTrash()), findsNothing);
      expect(find.text(s.resourcecenterAddHere()), findsNothing);
      expect(b.posts, isEmpty);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      await finish(t, b.f);
    },
  );

  testWidgets(
    'hold anchors to the pointer, flips, clamps, never taps on release',
    (t) async {
      final b = await setup(t, width: 320, height: 430);
      final row = key('shared-node-$catalogParent');
      final p = t.getCenter(row) + const Offset(112, 0);
      final g = await t.startGesture(p);
      await t.pump(const Duration(milliseconds: 451));
      await g.up();
      await t.pumpAndSettle();
      final rect = t.getRect(key('shared-actions'));
      expect(rect.right, lessThanOrEqualTo(312));
      expect(rect.bottom, closeTo(p.dy - 16, 1));
      expect(find.text('Draft'), findsNothing);
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
      await tap(t, find.text(s.resourcecenterRename()));
      await t.enterText(key('shared-name'), 'Planning');
      await t.tap(key('shared-confirm'));
      await until(
        t,
        () =>
            b.posts.isNotEmpty &&
            key('shared-name').evaluate().isEmpty &&
            find.text('Planning').evaluate().isNotEmpty,
      );
      expect(b.posts, ['update-name']);
      await finish(t, b.f);
    },
  );

  testWidgets('create in folder, collision, cancel and confirm trash', (
    t,
  ) async {
    final b = await setup(t);
    await tap(t, find.text('Reviews'));
    await tap(t, find.text(s.resourcecenterAddHere()));
    await tap(t, find.text(s.resourcecenterAddFile()));
    await t.enterText(key('shared-name'), ' draft ');
    await tap(t, key('shared-confirm'));
    expect(find.text(s.resourcecenterBadName()), findsOneWidget);
    expect(b.posts, isEmpty);
    await t.enterText(key('shared-name'), 'Brief');
    await t.tap(key('shared-confirm'));
    await until(
      t,
      () =>
          b.posts.isNotEmpty &&
          key('shared-name').evaluate().isEmpty &&
          find.text('Brief').evaluate().isNotEmpty,
    );
    await t.pumpAndSettle();
    for (final cancel in [true, false]) {
      await t.longPress(find.text('Brief'));
      await t.pumpAndSettle();
      await tap(t, find.text(s.resourcecenterTrash()));
      expect(find.text('Product / Reviews / Brief'), findsOneWidget);
      if (cancel) {
        await tap(t, find.text(s.resourcecenterCancel()));
        expect(b.posts, ['page-view']);
      } else {
        await t.tap(key('shared-confirm'));
        await until(
          t,
          () =>
              b.posts.length == 2 &&
              find.text('Brief').evaluate().isEmpty &&
              find.text('Reviews').evaluate().isNotEmpty,
        );
      }
    }
    expect(b.posts, ['page-view', 'move-to-trash']);
    await finish(t, b.f);
  });

  testWidgets(
    'scroll and cancel never trigger a menu, revoked role prevents write',
    (t) async {
      final b = await setup(t);
      final row = find.text('Reviews');
      final g = await t.startGesture(t.getCenter(row));
      await g.moveBy(const Offset(12, 0));
      await t.pump(const Duration(milliseconds: 600));
      await g.cancel();
      await t.pumpAndSettle();
      expect(key('shared-actions'), findsNothing);
      final first = await t.startGesture(t.getCenter(row), pointer: 10);
      final second = await t.startGesture(
        t.getCenter(find.text('Locked')),
        pointer: 11,
      );
      await t.pump(const Duration(milliseconds: 600));
      await first.cancel();
      await second.cancel();
      await t.pumpAndSettle();
      expect(key('shared-actions'), findsNothing);
      await t.longPress(row);
      await t.pumpAndSettle();
      await tap(t, find.text(s.resourcecenterRename()));
      await t.enterText(key('shared-name'), 'Planning');
      b.role = 'Guest';
      await t.tap(key('shared-confirm'));
      await until(
        t,
        () => find.text(s.resourcecenterSharedChanged()).evaluate().isNotEmpty,
      );
      expect(b.posts, isEmpty);
      await finish(t, b.f);
    },
  );

  test(
    'tree mutations revalidate identities and descendants and preserve extra',
    () async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previous);
      final f = await CatalogFixture.create();
      addTearDown(f.close);
      final b = _Backend(f);
      final tree = await f.service.sharedTree(catalogWorkspace),
          n = tree.nodes[catalogParent]!;
      Future<void> change(SharedNode target, SharedMutation action) =>
          f.service.mutateShared(
            tree,
            target,
            action,
            name: 'Files',
            stillActive: () => true,
          );
      await expectLater(
        change(tree.nodes[catalogSibling]!, SharedMutation.rename),
        throwsA(isA<SharedTreeChanged>()),
      );
      await change(n, SharedMutation.folder);
      expect(b.children.last['extra'], {
        'font': 'original',
        'openmuse_folder': true,
      });
      expect(
        (await f.service.sharedTree(
          catalogWorkspace,
        )).nodes[catalogParent]!.children.last.folder,
        isTrue,
      );
      await expectLater(
        change(n, SharedMutation.trash),
        throwsA(isA<SharedTreeChanged>()),
      );
      f.auth.switchTo('bob');
      await expectLater(change(n, SharedMutation.rename), throwsA(anything));
      expect(b.posts, ['page-view', 'update-extra']);
    },
  );

  testWidgets('top-level new file asks for a visible writable parent', (
    t,
  ) async {
    final b = await setup(t);
    await tap(t, key('shared-create-$catalogWorkspace'));
    await tap(t, find.text(s.resourcecenterAddFile()));
    expect(b.posts, isEmpty);
    await tap(t, key('shared-destination-$catalogParent'));
    expect(find.text('Product / Reviews'), findsOneWidget);
    await t.enterText(key('shared-name'), 'Decision');
    await t.tap(key('shared-confirm'));
    await until(
      t,
      () =>
          b.posts.isNotEmpty &&
          key('shared-name').evaluate().isEmpty &&
          find.text('Decision').evaluate().isNotEmpty,
    );
    expect(b.posts, ['page-view']);
    await finish(t, b.f);
  });
  testWidgets('root folder identity survives rename, then moves to trash', (
    t,
  ) async {
    final b = await setup(t);
    await tap(t, key('shared-create-$catalogWorkspace'));
    await tap(t, find.text(s.resourcecenterNewFolder()));
    await t.enterText(key('shared-name'), 'Archive');
    await t.tap(key('shared-confirm'));
    await until(
      t,
      () =>
          b.posts.length == 1 &&
          key('shared-name').evaluate().isEmpty &&
          find.text('Archive').evaluate().isNotEmpty,
    );
    await t.pumpAndSettle();
    final id = b.roots.single['view_id'];
    final item = key('shared-node-$id');
    await t.longPress(item);
    await t.pumpAndSettle();
    expect(find.text(s.resourcecenterAddFile()), findsOneWidget);
    await tap(t, find.text(s.resourcecenterRename()));
    await t.enterText(key('shared-name'), 'Records');
    await t.tap(key('shared-confirm'));
    await until(
      t,
      () =>
          find.text('Archive').evaluate().isEmpty &&
          find.text('Records').evaluate().isNotEmpty,
    );
    await t.pumpAndSettle();
    await t.longPress(item);
    await t.pumpAndSettle();
    await tap(t, find.text(s.resourcecenterTrash()));
    expect(find.text('Product / Records'), findsOneWidget);
    await t.tap(key('shared-confirm'));
    await until(t, () => item.evaluate().isEmpty && b.posts.length == 3);
    expect(b.posts, ['space', 'update-name', 'move-to-trash']);
    await finish(t, b.f);
  });
  testWidgets('account change retires open confirmation without writing', (
    t,
  ) async {
    final b = await setup(t);
    await t.longPress(find.text('Reviews'));
    await t.pumpAndSettle();
    await tap(t, find.text(s.resourcecenterTrash()));
    expect(find.text('${s.resourcecenterSharedImpact()} · 1'), findsOneWidget);
    b.f.auth.switchTo('bob');
    await until(
      t,
      () =>
          key('shared-confirm').evaluate().isEmpty &&
          find.text('Reviews').evaluate().isNotEmpty,
    );
    expect(b.posts, isEmpty);
    await finish(t, b.f);
  });

  testWidgets('unobserved rename is reported and never replayed', (t) async {
    final b = await setup(t);
    b.skipNameUpdate = true;
    await t.longPress(find.text('Reviews'));
    await t.pumpAndSettle();
    await tap(t, find.text(s.resourcecenterRename()));
    await t.enterText(key('shared-name'), 'Proposal');
    await t.tap(key('shared-confirm'));
    await until(
      t,
      () =>
          find.text(s.resourcecenterSharedUnknown()).evaluate().isNotEmpty &&
          find.text('Reviews').evaluate().isNotEmpty,
    );
    expect(b.posts, ['update-name']);
    await finish(t, b.f);
  });
}
