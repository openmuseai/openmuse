import 'dart:convert';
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
}
