import 'dart:convert';
import 'dart:io';
import 'package:pdfrx/pdfrx.dart';
import 'package:pdf_rebuild_flutter/pdf_product_chrome.dart';
import 'package:openmuse_pdf_component/src/pdf_reader.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:openmuse_pdf_component/openmuse_pdf_component.dart';
import 'package:openmuse_pdf_product/openmuse_pdf_product.dart';
import 'package:pdf_rebuild_flutter/main.dart';

ResourceEditorSession session(
  List<int> bytes, {
  String mime = 'application/pdf',
}) {
  final record = ResourceRecord(
    identity: ResourceIdentity(
      scope: 'test',
      source: 'local',
      workspace: 'w',
      mount: 'm',
      resource: 'r',
    ),
    version: ResourceVersion(revision: 'v1', digest: resourceDigest(bytes)),
    descriptor: MuseResourceDescriptorV1(
      resourceRef: 'r',
      revision: 'v1',
      displayName: 'sample.pdf',
      mediaType: mime,
      format: const MuseResourceFormat(
        formatId: 'pdf',
        confidence: MuseFormatConfidence.claimed,
      ),
      capabilities: const [
        MuseResourceCapability.describe,
        MuseResourceCapability.materialize,
      ],
      security: const MuseResourceSecurity(
        classification: MuseSecurityClassification.internal,
        activeContent: MuseActiveContent.unknown,
      ),
    ),
    sourceLabel: 'Local',
    location: const ['Documents'],
    parentRef: 'root',
    metadataRevision: 1,
  );
  return ResourceEditorSession(
    opened: OpenedResource(
      reference: ResourceReference(identity: record.identity),
      content: ResourceContent(record, bytes),
    ),
    lifetime: ResourceSessionLifetime(),
    allowEditing: false,
    commitContent: (_, _, _) async => fail('Unexpected write'),
    onOpened: (_) {},
    onChanged: (_) {},
  );
}

// Build a two-page document in memory. No fixture is shipped with the reader.
Uint8List sample() {
  const paint = '0 0 50 50 re f\n';
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>',
    for (final width in [100, 200])
      '<< /Type /Page /Parent 2 0 R /Resources << >> /MediaBox [0 0 $width 150] /Contents 5 0 R >>',
    '<< /Length ${paint.length} >>\nstream\n${paint}endstream',
  ];
  final out = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (final object in objects) {
    offsets.add(out.length);
    out.writeln('${offsets.length} 0 obj\n$object\nendobj');
  }
  final start = out.length;
  out.writeln('xref\n0 6\n0000000000 65535 f ');
  for (final offset in offsets) {
    out.writeln('${offset.toString().padLeft(10, '0')} 00000 n ');
  }
  out.writeln('trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n$start\n%%EOF');
  return ascii.encode(out.toString());
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final host = OpenMusePluginContext(
    executeHostCommand: (_, _) async => fail('Unexpected host command'),
  );
  Future<Uint8List> read(String name) async => Uint8List.sublistView(
    await rootBundle.load('packages/pdf_rebuild_flutter/assets/product/$name'),
  );
  test(
    'localizes signed labels without changing the commands or document',
    () async {
      final product = await VerifiedPdfProduct.loadSurface(read);
      final english = product.forLocale('en-US');
      final chinese = product.forLocale('zh-Hans');
      expect(
        english.chrome.statusBar['pageLabel'],
        'Page {current} of {total}',
      );
      expect(english.chrome.tabs.first['label'], 'Home');
      expect(chinese.chrome.tabs.first['label'], '开始');
      expect(
        chinese.chrome.statusBar['pageLabel'],
        '第 {current} 页，共 {total} 页',
      );
      expect(english.commands.keys, orderedEquals(chinese.commands.keys));
      expect(english.enabledFeatures, chinese.enabledFeatures);
      expect(
        english.chrome.tabs.map((e) => e['id']),
        orderedEquals(chinese.chrome.tabs.map((e) => e['id'])),
      );
      expect(
        jsonEncode([
          english.chrome.tabs,
          english.commands,
          english.chrome.dialogs,
          english.chrome.statusBar,
          english.chrome.menus,
          english.chrome.quickAccess,
          english.chrome.searchBar,
        ]),
        isNot(matches(RegExp('[一-龥]'))),
      );
    },
  );

  test('loads only signed product data and rejects altered inputs', () async {
    final product = await VerifiedPdfProduct.loadSurface(read);
    expect(
      product.enabledFeatures,
      containsAll(['pdf.read', 'pdf.view', 'pdf.textEdit']),
    );
    for (final file in [
      'catalog.json',
      'catalog.signature.json',
      'chrome.json',
      'commands.json',
      'features.json',
      'icons.json',
      'product.json',
    ]) {
      await expectLater(
        VerifiedPdfProduct.loadSurface((name) async {
          final bytes = Uint8List.fromList(await read(name));
          if (name == file) bytes[0] ^= 1;
          return bytes;
        }),
        throwsFormatException,
      );
    }
  });
  test('inactive and non-PDF resources never enter the handler', () async {
    final p = OpenMusePdfComponent();
    final record = session(sample()).record;
    expect(await p.probeResource(record, ResourceOpenIntent.view), isFalse);
    await p.activate(host);
    expect(
      await p.probeResource(
        session([], mime: 'image/png').record,
        ResourceOpenIntent.edit,
      ),
      isFalse,
    );
    await p.deactivate();
    expect(await p.probeResource(record, ResourceOpenIntent.edit), isFalse);
  });
  testWidgets(
    'mobile reader omits the entire PDF shell for sessions and previews',
    (tester) async {
      if (!OpenMusePdfComponent.supported) return;
      final plugin = OpenMusePdfComponent(readerOnly: true);
      await plugin.activate(host);
      final doc = session(sample());
      expect(
        plugin.descriptor.permissions,
        isNot(contains('filesystem.workspace.write')),
      );
      expect(plugin.resourceHandlers.single.editable, isFalse);
      expect(
        await plugin.probeResource(doc.record, ResourceOpenIntent.view),
        isTrue,
      );
      expect(
        await plugin.probeResource(doc.record, ResourceOpenIntent.edit),
        isFalse,
      );
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      final ctx = tester.element(find.byType(Scaffold));
      final body = plugin.buildResourceEditor(
        ctx,
        plugin.resourceHandlers.single.id,
        doc,
      );
      Future<void> checkReader(Widget surface) async {
        await tester.pumpWidget(MaterialApp(home: Scaffold(body: surface)));
        for (
          int i = 0;
          i < 40 && find.byType(PdfViewer).evaluate().isEmpty;
          i++
        ) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(find.byType(PdfReader), findsOneWidget);
        expect(find.byType(PdfWorkspace, skipOffstage: false), findsNothing);
        expect(find.byType(PdfProductShell, skipOffstage: false), findsNothing);
        expect(find.byType(IconButton), findsNothing);
        if (Platform.environment.containsKey('KSP_MAC_EDIT_DYLIB')) {
          final viewer = tester.widget<PdfViewer>(find.byType(PdfViewer));
          expect(
            (viewer.documentRef as PdfDocumentRefDirect).document.pages.length,
            2,
          );
          expect(viewer.params.panEnabled, isTrue);
          expect(viewer.params.scaleEnabled, isTrue);
          final controller = viewer.controller!;
          for (
            var i = 0;
            i < 20 && (!controller.isReady || controller.pageNumber == null);
            i++
          ) {
            await tester.pump(const Duration(milliseconds: 50));
          }
          expect(controller.isReady, isTrue);
          await controller.goToPage(pageNumber: 2, duration: Duration.zero);
          await tester.pump(const Duration(milliseconds: 200));
          expect(controller.pageNumber, 2);
          final beforeZoom = controller.currentZoom;
          await controller.setZoom(
            Offset.zero,
            beforeZoom * 1.25,
            duration: Duration.zero,
          );
          await tester.pump();
          expect(controller.currentZoom, greaterThan(beforeZoom));
          expect(
            find.byType(PdfProductShell, skipOffstage: false),
            findsNothing,
          );
          expect(
            tester.getRect(find.byType(PdfViewer)),
            tester.getRect(find.byType(Scaffold)),
          );
        }
      }

      await checkReader(body);
      expect(doc.onNavigationBack, isNull);
      expect(doc.flushPendingChanges, isNull);
      doc.lifetime!.invalidate();
      await tester.pump();
      expect(find.byType(PdfReader), findsNothing);
      await checkReader(plugin.previewBytes(sample()));
      await plugin.deactivate();
      await tester.pump();
      expect(find.byType(PdfReader), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
  testWidgets(
    'session revocation removes the reader without write authority',
    (tester) async {
      final plugin = OpenMusePdfComponent();
      await plugin.activate(host);
      final doc = session(sample());
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      final ctx = tester.element(find.byType(Scaffold));
      expect(
        () => plugin.buildEditor(
          ctx,
          OpenMuseResource(
            uri: Uri.parse('file:///blocked.pdf'),
            displayName: 'blocked.pdf',
          ),
        ),
        throwsUnsupportedError,
      );
      expect(
        () => plugin.buildResourceEditor(ctx, 'other', doc),
        throwsA(isA<ResourceFailure>()),
      );
      if (!OpenMusePdfComponent.supported) {
        await plugin.deactivate();
        return;
      }
      final body = plugin.buildResourceEditor(
        ctx,
        plugin.resourceHandlers.single.id,
        doc,
      );
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: body)));
      for (
        int i = 0;
        i < 30 && find.byType(PdfWorkspace).evaluate().isEmpty;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      final workspace = tester.widget<PdfWorkspace>(find.byType(PdfWorkspace));
      expect(workspace.enabledFeatures, isNot(contains('pdf.textEdit')));
      expect(workspace.saveDocument, isNull);
      expect(workspace.saveCopyDocument, isNull);
      doc.lifetime!.invalidate();
      await tester.pump();
      expect(find.byType(PdfWorkspace), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
      await plugin.deactivate();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
  testWidgets(
    'Host write grant expires for original and copy',
    (tester) async {
      if (!OpenMusePdfComponent.supported) return;
      final plugin = OpenMusePdfComponent();
      await plugin.activate(host);
      final original = session(sample());
      var commits = 0, copies = 0;
      final doc =
          ResourceEditorSession(
              opened: original.opened,
              lifetime: ResourceSessionLifetime(),
              allowEditing: true,
              commitContent: (version, bytes, key) async {
                expect(version, original.record.version);
                expect(bytes, sample());
                expect(key, isNotEmpty);
                commits++;
                return original.record;
              },
              onOpened: (_) {},
              onChanged: (_) {},
            )
            ..saveCopyContent = (name, bytes) async {
              expect(name, matches(r'^sample-copy-\d+\.pdf$'));
              expect(bytes, sample());
              copies++;
              return original.record;
            };
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      final ctx = tester.element(find.byType(Scaffold));
      final body = plugin.buildResourceEditor(
        ctx,
        plugin.resourceHandlers.single.id,
        doc,
      );
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: body)));
      for (
        int i = 0;
        i < 30 && find.byType(PdfWorkspace).evaluate().isEmpty;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      final workspace = tester.widget<PdfWorkspace>(find.byType(PdfWorkspace));
      expect(workspace.enabledFeatures, contains('pdf.textEdit'));
      expect(doc.onNavigationBack, isNotNull);
      workspace.onUnsavedChangesChanged!(true);
      await workspace.saveCopyDocument!(sample(), 'sample.pdf');
      expect(doc.dirty, isTrue);
      await workspace.saveDocument!(sample());
      expect(doc.dirty, isFalse);
      doc.lifetime!.invalidate();
      await expectLater(
        workspace.saveCopyDocument!(sample(), 'sample.pdf'),
        throwsA(isA<ResourceFailure>()),
      );
      await expectLater(
        workspace.saveDocument!(sample()),
        throwsA(isA<ResourceFailure>()),
      );
      expect((commits, copies), (1, 1));
      await tester.pumpWidget(const SizedBox.shrink());
      expect(doc.onNavigationBack, isNull);
      expect(doc.flushPendingChanges, isNull);
      await tester.pump(const Duration(seconds: 1));
      await plugin.deactivate();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
}
