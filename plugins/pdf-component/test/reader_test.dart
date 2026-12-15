import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_pdf_component/openmuse_pdf_component.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:pdfrx/pdfrx.dart';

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
    executeHostCommand: (_, _) async => fail('No host commands expected'),
  );
  test('only active read-only PDF sessions are eligible', () async {
    final plugin = OpenMusePdfComponent();
    final record = session(sample()).record;
    expect(
      await plugin.probeResource(record, ResourceOpenIntent.view),
      isFalse,
    );
    await plugin.activate(host);
    expect(plugin.resourceHandlers.single.editable, isFalse);
    expect(await plugin.probeResource(record, ResourceOpenIntent.view), isTrue);
    expect(
      await plugin.probeResource(record, ResourceOpenIntent.edit),
      isFalse,
    );
    expect(
      await plugin.probeResource(
        session([], mime: 'image/png').record,
        ResourceOpenIntent.view,
      ),
      isFalse,
    );
    await plugin.deactivate();
    expect(
      await plugin.probeResource(record, ResourceOpenIntent.view),
      isFalse,
    );
  });

  testWidgets(
    'revocation unmounts the presentation and reactivation cannot revive it',
    (tester) async {
      final plugin = OpenMusePdfComponent();
      await plugin.activate(host);
      final doc = session([]);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) {
                return plugin.buildResourceEditor(
                  context,
                  plugin.resourceHandlers.single.id,
                  doc,
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.refresh), findsOneWidget);
      await tester.tap(find.byIcon(Icons.refresh));
      await tester.pumpAndSettle();
      doc.lifetime!.invalidate();
      await tester.pump();
      expect(find.byIcon(Icons.refresh), findsNothing);
      await plugin.deactivate();
      await plugin.activate(host);
      await tester.pump();
      expect(find.byIcon(Icons.refresh), findsNothing);
    },
  );

  test(
    'renders two pages without mutating the input and rejects broken data',
    () async {
      if (!kIsWeb) {
        // Flutter's test runner does not load the app's CocoaPods framework.
        // Resolve only the native asset supplied by the locked build hook.
        final manifest = jsonDecode(
          await rootBundle.loadString('NativeAssetsManifest.json'),
        );
        final assets = (manifest['native-assets'] as Map).values.single;
        final module = assets['package:pdfium_dart/libpdfium'];
        expect(module.first, 'absolute');
        Pdfrx.pdfiumModulePath = module.last;
      }
      Pdfrx.cacheDirectoryPath = '.';
      await pdfrxFlutterInitialize();
      final bytes = sample();
      final doc = await PdfDocument.openData(
        bytes,
        sourceName: 'test',
        useProgressiveLoading: false,
      );
      try {
        expect(doc.pages.map((p) => p.width), [100, 200]);
        for (final page in doc.pages) {
          final image = (await page.render())!;
          try {
            expect(image.height, 150);
            expect(image.pixels, contains(0));
            expect(image.pixels, contains(255));
          } finally {
            image.dispose();
          }
        }
      } finally {
        await doc.dispose();
      }
      expect(bytes, sample());
      await expectLater(
        PdfDocument.openData(
          Uint8List.fromList([1, 2, 3]),
          sourceName: 'broken',
        ),
        throwsA(isA<Exception>()),
      );
    },
  );
}
