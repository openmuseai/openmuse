import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';
import 'package:openmuse_auth_gotrue/openmuse_auth_gotrue.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:openmuse_host/main.dart' as application;
import 'package:openmuse_host/src/host/openmuse_app.dart';
import 'package:openmuse_host/src/host/pdf_product_plugin.dart';
import 'package:openmuse_resource_center_host/openmuse_resource_center_host.dart';
import 'package:pdf_rebuild_flutter/pdf_product_chrome.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:pdf_rebuild_flutter/product_pdf_document.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'OpenMuse application opens signed PDF, navigates and reopens a real file',
    (tester) async {
      final evidence = Directory(
        Platform.environment['PDF_APPLICATION_EVIDENCE']!,
      );
      await evidence.create(recursive: true);
      final manifestFile = File(
        Platform.environment['PDF_APPLICATION_CORPUS_MANIFEST']!,
      );
      final manifest = jsonDecode(await manifestFile.readAsString()) as Map;
      final cycles = <Map<String, Object?>>[];
      final inputs = <Map<String, Object?>>[];
      Future<void> until(bool Function() ready, String step) async {
        debugPrint('PDF APPLICATION waiting: $step');
        final end = DateTime.now().add(const Duration(seconds: 120));
        while (!ready() && DateTime.now().isBefore(end)) {
          await tester.pump(const Duration(milliseconds: 100));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
        }
        expect(ready(), isTrue, reason: step);
        debugPrint('PDF APPLICATION ready: $step');
      }

      Future<void> screenshot(String name) async {
        await tester.pump(const Duration(milliseconds: 500));
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byType(RepaintBoundary).first,
        );
        final image = await boundary.toImage(pixelRatio: 1);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        await File(
          '${evidence.path}/$name.png',
        ).writeAsBytes(data!.buffer.asUint8List());
        image.dispose();
      }

      Future<void> revealResource(String name) async {
        // Commit the source selection frame before inspecting its retained list.
        await tester.pump(const Duration(milliseconds: 300));
        final scroller = find.descendant(
          of: find.byType(ResourceCenterView),
          matching: find.byWidgetPredicate((w) =>
              w is Scrollable && w.axisDirection == AxisDirection.down),
        ).hitTestable().first;
        await until(() => scroller.evaluate().isNotEmpty, 'actual resource list scrollable');
        // Position the retained list before driving the real resource row.
        // This is test viewport setup; opening and zooming use app controls.
        tester.state<ScrollableState>(scroller).position.jumpTo(0);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.scrollUntilVisible(
          find.text(name), 240, scrollable: scroller, maxScrolls: 40,
        );
      }

      final widget = await tester.runAsync(() async {
        final release = await loadInstalledRelease();
        final region = release.regions.firstWhere((r) => r.available);
        return application.bootOpenMuseHost(installation: region.bundle!);
      });
      await tester.pumpWidget(widget!);
      await until(
        () => find.byType(OpenMuseHostApp).evaluate().isNotEmpty,
        'actual OpenMuse boot factory built the full Host',
      );
      final host = tester.widget<OpenMuseHostApp>(find.byType(OpenMuseHostApp));
      await until(
        () =>
            find.byType(OpenMuseLoginScreen).evaluate().isNotEmpty ||
            find
                .byKey(const ValueKey('desktop-resource-center'))
                .evaluate()
                .isNotEmpty,
        'normal authentication gate or PDF view ready',
      );
      if (find.byType(OpenMuseLoginScreen).evaluate().isNotEmpty) {
        final login = tester.widget<OpenMuseLoginScreen>(
          find.byType(OpenMuseLoginScreen).first,
        );
        await tester.tap(find.byKey(const ValueKey('auth.anonymous')));
        await until(
          () => login.authentication.snapshot.isAuthenticated,
          'real OpenMuse offline login action',
        );
        expect(
          login.authentication.snapshot.identity?.subject,
          'local.anonymous',
        );
      }
      expect(
        host.registry.plugin(pdfProductId),
        isA<OpenMusePdfProductPlugin>(),
      );
      await until(
        () => host.resources?.value != null,
        'OpenMuse local resource center ready',
      );
      final center = host.resources!.value!;
      Future<void> showHomeAction() async {
        final entry = find
            .byKey(const ValueKey('desktop-resource-center'))
            .hitTestable();
        if (entry.evaluate().isEmpty) {
          final activity = find
              .byKey(const ValueKey('activity-home'))
              .hitTestable();
          await until(
            () => activity.evaluate().isNotEmpty,
            'Home activity available',
          );
          await tester.tap(activity.first);
          await tester.pump(const Duration(milliseconds: 300));
        }
      }

      for (final sample in manifest['cases'] as List) {
        final id = sample['id'] as String;
        final expectedPages = sample['pages'] as int;
        final file = File('${manifestFile.parent.path}/${sample['file']}');
        final input = await file.readAsBytes();
        final before = sha256.convert(input).toString();
        expect(before, sample['sha256']);
        final name = 'PDF Desktop corpus $id.pdf';
        await tester.runAsync(
          () => center.documents.create(
            parentRef: 'root',
            name: name,
            mediaType: 'application/pdf',
            bytes: input,
            idempotencyKey: 'pdf-desktop-corpus-v1-$id',
            access: center.hub.access('pdf-application-fixture'),
          ),
        );
        for (var cycle = 0; cycle < 2; cycle++) {
          await showHomeAction();
          await until(
            () => find
                .byKey(const ValueKey('desktop-resource-center'))
                .hitTestable()
                .evaluate()
                .isNotEmpty,
            'actual Workbench Home action ready',
          );
          await tester.tap(
            find.byKey(const ValueKey('desktop-resource-center')),
          );
          await tester.pump(const Duration(milliseconds: 600));
          final local = find.byKey(const ValueKey('resource-section-local'));
          await until(
            () => local.hitTestable().evaluate().isNotEmpty,
            'actual Home resource section',
          );
          await tester.tap(local);
          await tester.pump(const Duration(milliseconds: 300));
          final source = find.byKey(
            ValueKey('resource-source-${center.documents.source.key}'),
          );
          await until(
            () => source.hitTestable().evaluate().isNotEmpty,
            'actual local documents source',
          );
          await tester.tap(source);
          await until(
            () =>
                center.controller.selectedSourceKey ==
                    center.documents.source.key &&
                !center.controller.loading,
            'Home documents loaded',
          );
          await revealResource(name);
          await until(
            () => find.text(name).hitTestable().evaluate().isNotEmpty,
            'PDF listed in real resource UI',
          );
          await screenshot('openmuse-desktop-$id-resource-list-$cycle');
          await tester.tap(find.text(name).hitTestable().first);
          final picker = find.byKey(const ValueKey('resource-handler-open'));
          await until(
            () =>
                find.byType(PdfProductShell).evaluate().isNotEmpty ||
                picker.evaluate().isNotEmpty,
            'normal PDF handler selection',
          );
          if (picker.evaluate().isNotEmpty) {
            final choice = find.byWidgetPredicate(
              (w) =>
                  w.key is ValueKey<String> &&
                  (w.key! as ValueKey<String>).value.startsWith(
                    'resource-handler-',
                  ) &&
                  (w.key! as ValueKey<String>).value.contains(
                    'io.openmuse/pdf',
                  ),
            );
            expect(choice, findsOneWidget);
            await tester.tap(choice);
            await tester.pump();
            await tester.tap(picker);
          }
          await until(
            () =>
                find.byType(PdfProductShell).evaluate().isNotEmpty &&
                find.byType(PdfViewer).evaluate().isNotEmpty,
            'PDF opened through real workspace route',
          );
          await tester.pumpAndSettle(
            const Duration(milliseconds: 100),
            EnginePhase.sendSemanticsUpdate,
            const Duration(seconds: 30),
          );
          final shell = tester.widget<PdfProductShell>(
            find.byType(PdfProductShell),
          );
          expect(shell.pageCount, expectedPages);
          final viewer = tester.widget<PdfViewer>(find.byType(PdfViewer));
          final controller = viewer.controller!;
          expect(controller.isReady, isTrue);
          expect(controller.document, isA<ProductPdfDocument>());
          final rasters = <String>[];
          for (final page in controller.document.pages) {
            expect(page.width, closeTo(sample['width'] as num, 0.01));
            expect(page.height, closeTo(sample['height'] as num, 0.01));
            final image = await page.render(
              width: 256,
              height: 256,
              fullWidth: 256,
              fullHeight: 256,
            );
            expect(image, isNotNull);
            expect(image!.pixels.any((b) => b != 255), isTrue);
            for (final probe in (sample['pixelProbes'] as List? ?? const [])) {
              final x = ((probe['x'] as num) * 256).floor(),
                  y = ((probe['y'] as num) * 256).floor();
              final expected = probe['bgra'] as List;
              for (var channel = 0; channel < 4; channel++) {
                expect(
                  image.pixels[(y * 256 + x) * 4 + channel],
                  closeTo(expected[channel] as num, probe['tolerance'] as num),
                  reason: '$id ${probe['id']} BGRA channel $channel',
                );
              }
            }
            rasters.add(sha256.convert(image.pixels).toString());
            image.dispose();
          }
          final beforeZoom = controller.currentZoom;
          await tester.tap(
            find
                .byKey(const ValueKey('pdf-status-zoom-in'))
                .hitTestable()
                .first,
          );
          await tester.pump(const Duration(milliseconds: 300));
          expect(controller.currentZoom, greaterThan(beforeZoom));
          final zoomAfter = controller.currentZoom;
          await controller.goToPage(
            pageNumber: expectedPages,
            anchor: PdfPageAnchor.topLeft,
            duration: Duration.zero,
          );
          await tester.pump(const Duration(milliseconds: 500));
          expect(controller.pageNumber, expectedPages);
          await screenshot('openmuse-desktop-$id-cycle-$cycle');
          cycles.add({
            'sample': id,
            'rasters': rasters,
            'cycle': cycle,
            'pageCount': shell.pageCount,
            'pageNumber': controller.pageNumber,
            'zoomBefore': beforeZoom,
            'zoomAfter': zoomAfter,
            'zoomAfterPageNavigation': controller.currentZoom,
          });
          await tester.tap(find.byIcon(Icons.close).hitTestable().first);
          await until(
            () => find.byType(PdfProductShell).evaluate().isEmpty,
            'real workspace tab closed',
          );
        }
        expect(
          cycles[cycles.length - 1]['rasters'],
          cycles[cycles.length - 2]['rasters'],
        );
        expect(sha256.convert(await file.readAsBytes()).toString(), before);
        inputs.add({'id': id, 'sha256': before, 'inputUnchanged': true});
      }

      Future<void> openNamed(String name) async {
        await showHomeAction();
        await until(
          () => find
              .byKey(const ValueKey('desktop-resource-center'))
              .hitTestable()
              .evaluate()
              .isNotEmpty,
          'Workbench Home ready',
        );
        await tester.tap(find.byKey(const ValueKey('desktop-resource-center')));
        final local = find.byKey(const ValueKey('resource-section-local'));
        await until(
          () => local.hitTestable().evaluate().isNotEmpty,
          'Home local section',
        );
        await tester.tap(local);
        await tester.pump(const Duration(milliseconds: 200));
        final source = find.byKey(
          ValueKey('resource-source-${center.documents.source.key}'),
        );
        await until(
          () => source.hitTestable().evaluate().isNotEmpty,
          'Home documents source',
        );
        await tester.tap(source);
        await until(
          () =>
              center.controller.selectedSourceKey ==
                  center.documents.source.key &&
              !center.controller.loading,
          'Home documents loaded',
        );
        await revealResource(name);
        final row = find.text(name).hitTestable();
        await until(() => row.evaluate().isNotEmpty, 'resource listed in Home');
        await tester.tap(row.first);
        final open = find.byKey(const ValueKey('resource-handler-open'));
        await until(
          () =>
              find.byType(PdfProductShell).evaluate().isNotEmpty ||
              open.evaluate().isNotEmpty,
          'PDF route or handler picker',
        );
        if (open.evaluate().isNotEmpty) {
          final choice = find.byWidgetPredicate(
            (w) =>
                w.key is ValueKey<String> &&
                (w.key! as ValueKey<String>).value.startsWith(
                  'resource-handler-',
                ) &&
                (w.key! as ValueKey<String>).value.contains('io.openmuse/pdf'),
          );
          expect(choice, findsOneWidget);
          await tester.tap(choice);
          await tester.pump();
          await tester.tap(open);
        }
      }

      const invalidName = 'PDF desktop corrupt acceptance.pdf';
      final invalidBytes = Uint8List.fromList(
        utf8.encode('%PDF-1.7\ninvalid-object-tree\n'),
      );
      debugPrint('PDF APPLICATION creating malformed resource');
      final invalidRecord = await center.documents.create(
        parentRef: 'root',
        name: invalidName,
        mediaType: 'application/pdf',
        bytes: invalidBytes,
        idempotencyKey: 'pdf-desktop-corrupt-v1',
        access: center.hub.access('pdf-application-error-fixture'),
      );
      debugPrint('PDF APPLICATION malformed resource created');
      await openNamed(invalidName);
      await until(
        () => find
            .byKey(const ValueKey('pdf-open-error'))
            .hitTestable()
            .evaluate()
            .isNotEmpty,
        'visible invalid PDF error in actual application',
      );
      expect(find.byType(PdfViewer), findsNothing);
      await screenshot('openmuse-desktop-corrupt-error');
      await tester.tap(find.byIcon(Icons.close).hitTestable().first);
      await until(
        () => find.byType(PdfProductShell).evaluate().isEmpty,
        'close failed PDF',
      );
      final rejectedContent = await center.hub
          .provider(invalidRecord.identity)
          .read(
            invalidRecord.identity.resource,
            invalidRecord.version,
            center.hub.access('pdf-error-input-integrity'),
          );
      expect(
        sha256.convert(rejectedContent.bytes),
        sha256.convert(invalidBytes),
      );
      await openNamed('PDF Desktop corpus editable.pdf');
      await until(
        () =>
            find.byType(PdfViewer).evaluate().isNotEmpty &&
            tester
                    .widget<PdfProductShell>(find.byType(PdfProductShell))
                    .pageCount ==
                2,
        'valid PDF recovers after malformed input',
      );
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      expect(
        tester.widget<PdfViewer>(find.byType(PdfViewer)).controller!.document,
        isA<ProductPdfDocument>(),
      );
      await screenshot('openmuse-desktop-recovered');
      await tester.tap(find.byIcon(Icons.close).hitTestable().first);
      await until(
        () => find.byType(PdfProductShell).evaluate().isEmpty,
        'close recovered PDF',
      );

      final result = {
        'corruptRejected': true,
        'recoveredAfterCorrupt': true,
        'profile': 'openmuse-pdf-application-e2e/1',
        'platform': 'macos',
        'fullApplication': true,
        'entry': 'OpenMuse boot factory + production offline login UI',
        'authenticationMode': 'local.anonymous',
        'pluginId': pdfProductId,
        'inputs': inputs,
        'corpusCases': inputs.length,
        'zoomThroughUi': true,
        'inputUnchanged': true,
        'resourceCenterUi': true,
        'nativeProductDocument': true,
        'cycles': cycles,
        'status': 'passed',
      };
      binding.reportData = result;
      await File(
        '${evidence.path}/application-result.json',
      ).writeAsString(jsonEncode(result));
    },
    timeout: const Timeout(Duration(minutes: 6)),
  );
}
