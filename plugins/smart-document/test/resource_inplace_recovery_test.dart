import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:openmuse_appflowy_editor/appflowy_editor.dart';
import 'package:openmuse_smart_document/openmuse_smart_document.dart';
import 'package:openmuse_smart_document_plugin/openmuse_smart_document_plugin.dart';
import 'resource_scope_test.dart' as fixture;

ResourceEditorSession offlineSession(List<int> bytes) {
  final original = fixture.session(bytes, allowEditing: false);
  final record = ResourceRecord.fromJson({
    ...original.record.toJson(),
    'readOnly': true,
  });
  final session = ResourceEditorSession(
    opened: OpenedResource(
      reference: record.reference(),
      content: ResourceContent(record, bytes, sourceOffline: true),
    ),
    allowEditing: false,
    requestedEditing: true,
    commitContent: original.commitContent,
    onOpened: (_) {},
    onChanged: (_) {},
  );
  original.dispose();
  return session;
}

Future<void> until(WidgetTester t, bool Function() ready) async {
  for (var i = 0; i < 100 && !ready(); i++) {
    await t.pump(const Duration(milliseconds: 20));
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
  }
  expect(ready(), isTrue);
}

Future<T> drive<T>(WidgetTester t, Future<T> Function() action) async {
  var done = false;
  T? result;
  Object? failure;
  action().then(
    (value) {
      result = value;
      done = true;
    },
    onError: (Object error, StackTrace stack) {
      failure = error;
      done = true;
    },
  );
  await until(t, () => done);
  if (failure != null) Error.throwWithStackTrace(failure!, StackTrace.current);
  return result as T;
}

void main() {
  late Directory directory;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('smartdoc-inplace-real-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => directory.path,
        );
  });
  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    await directory.delete(recursive: true);
  });
  testWidgets(
    'in-place fresh source admission reuses original core, readonly projection, stable selection and close checkpoint',
    (t) async {
      SmartDocumentController? observed;
      var owners = 0;
      final plugin = OpenMuseSmartDocumentPlugin(
        storeFactory: (_) async => fixture.Memory(),
        contentObserverFactory: (_, controller) {
          owners++;
          observed = controller;
          return () {};
        },
      );
      late ResourceSeed seed;
      await t.runAsync(() async {
        seed = await plugin.createResource('smart-document.document', {});
      });
      final decoded = OpenMuseSmartDocumentPlugin.decode(seed.bytes);
      late SmartDocumentController peer;
      await t.runAsync(() async {
        peer = await SmartDocumentController.open(
          core: NativeDocumentCore(),
          store: fixture.Memory(),
          objectId: decoded['objectId'] as String,
          initialDocState: decoded['docState'] as String,
        );
        await peer.editor.apply(
          peer.editor.transaction..insertText(peer.blocks.first, 0, '原始正文'),
        );
      });
      List<int> export() => utf8.encode(
        jsonEncode({...decoded, 'docState': peer.snapshot['docState']}),
      );
      final root = offlineSession(export());
      var commits = 0;
      ResourceEditorSession? successor;
      Widget builder(BuildContext context, ResourceEditorSession session) =>
          plugin.buildResourceEditor(
            context,
            'smart-document.document',
            session,
          );
      root.configureSourceRecovery(
        builder: builder,
        reload: () async {
          return successor = fixture.session(
            export(),
            revision: 'v2',
            beforeCommit: () async {
              commits++;
            },
          );
        },
      );
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ResourceEditorSessionScope(
              session: root,
              child: Builder(builder: (context) => builder(context, root)),
            ),
          ),
        ),
      );
      await until(
        t,
        () =>
            observed != null &&
            find.byType(SmartDocumentView).evaluate().isNotEmpty,
      );
      final originalOwner = observed!;
      final firstView = t.widget<SmartDocumentView>(
        find.byType(SmartDocumentView),
      );
      final readonly = firstView.presentation!;
      readonly.editor.selection = Selection.collapsed(
        Position(path: [0], offset: 2),
      );
      await t.pump();
      await t.runAsync(() async {
        await peer.editor.apply(
          peer.editor.transaction..insertText(peer.blocks.first, 0, '前缀'),
        );
      });
      final recovering = root.recoverOriginalSource();
      await until(
        t,
        () =>
            successor != null && identical(root.currentPresentation, successor),
      );
      print('DIAG recovered pointer; awaiting completion');
      await t.pump();
      expect(await recovering, isTrue);
      await t.pump();
      print('DIAG recovery complete');
      expect(owners, 1);
      expect(observed, same(originalOwner));
      expect(root.allowEditing, isFalse);
      expect(readonly.canWrite, isFalse);
      expect(originalOwner.editable, isTrue);
      final active = t.widget<SmartDocumentView>(
        find.byType(SmartDocumentView),
      );
      expect(active.controller, same(originalOwner));
      final editor = active.presentation?.editor ?? originalOwner.editor;
      expect(editor.selection?.start.offset, 4);
      print('DIAG selection preserved');
      await drive(t, () => originalOwner.insertParagraph('恢复后输入'));
      expect(originalOwner.canUndo, isTrue);
      await drive(t, () => originalOwner.history());
      expect(
        originalOwner.blocks.map((b) => b.delta?.toPlainText()).join(),
        isNot(contains('恢复后输入')),
      );
      await drive(t, () => originalOwner.history(redo: true));
      expect(
        originalOwner.blocks.map((b) => b.delta?.toPlainText()).join(),
        contains('恢复后输入'),
      );
      expect(readonly.canWrite, isFalse);
      expect(await drive(t, () => root.prepareToClose()), isTrue);
      expect(await drive(t, () => root.finalizeToClose()), isTrue);
      expect(commits, greaterThan(0));
      await t.pumpWidget(const SizedBox());
      root.dispose();
      await t.runAsync(() async {
        await successor!.released;
        await peer.close();
        await plugin.deactivate();
      });
      expect(originalOwner.isDisposed, isTrue);
    },
  );
}
