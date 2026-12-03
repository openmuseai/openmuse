import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:openmuse_mobile/main.dart' as application;
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';
import 'package:openmuse_resource_center_host/openmuse_resource_center_host.dart';
import 'package:openmuse_mobile/workbuddy/workbuddy_shell.dart';
import 'package:openmuse_pdf_component/openmuse_pdf_component.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf_rebuild_flutter/pdf_product_chrome.dart';
import 'package:pdf_rebuild_flutter/product_pdf_document.dart';
import 'package:pdfrx/pdfrx.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final errors = <String>[];
  final previous = reportTestException;
  reportTestException = (details, description) {
    errors.add(details.exceptionAsString());
    previous(details, description);
  };
  unawaited(
    binding.allTestsPassed.future.then((passed) async {
      final support = await getApplicationSupportDirectory();
      await File('${support.path}/pdf-application-result.json').writeAsString(
        jsonEncode({
          'profile': 'openmuse-pdf-application-e2e/1',
          'passed': passed,
          'errors': errors,
          'tests': binding.results.map((k, v) => MapEntry(k, v.toString())),
          'report': binding.reportData,
        }),
        flush: true,
      );
    }),
  );
  testWidgets(
    'OpenMuse Mobile resource UI opens signed native PDF and reopens it',
    (tester) async {
      final milestones = <String>[];
      Future<void> until(
        bool Function() ready,
        String step, {
        int seconds = 120,
      }) async {
        debugPrint('PDF APPLICATION waiting: $step');
        final end = DateTime.now().add(Duration(seconds: seconds));
        while (!ready() && DateTime.now().isBefore(end)) {
          await tester.pump(const Duration(milliseconds: 100));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
        }
        expect(ready(), isTrue, reason: step);
        debugPrint('PDF APPLICATION ready: $step');
        milestones.add(step);
      }

      final support = await getApplicationSupportDirectory();
      Future<void> screenshot(String name) async {
        await tester.pump(const Duration(milliseconds: 500));
        final release = File('${support.path}/pdf-application-release-$name');
        if (await release.exists()) await release.delete();
        await File(
          '${support.path}/pdf-application-stage',
        ).writeAsString(name, flush: true);
        await until(
          () => release.existsSync(),
          'device screenshot $name',
          seconds: 60,
        );
      }

      Future<void> revealResource(String name) async {
        // Commit the source selection frame before inspecting its retained list.
        await tester.pump(const Duration(milliseconds: 300));
        final scroller = find
            .descendant(
              of: find.byType(ResourceCenterView),
              matching: find.byWidgetPredicate(
                (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
              ),
            )
            .hitTestable()
            .first;
        await until(
          () => scroller.evaluate().isNotEmpty,
          'actual resource list scrollable',
        );
        // Position the retained list before driving the real resource row.
        // This is test viewport setup; opening and zooming use app controls.
        tester.state<ScrollableState>(scroller).position.jumpTo(0);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.scrollUntilVisible(
          find.text(name),
          240,
          scrollable: scroller,
          maxScrolls: 40,
        );
      }

      final release = await tester.runAsync(loadInstalledRelease);
      final app = await tester.runAsync(
        () => application.bootOpenMuseMobile(
          release!.regions.firstWhere((r) => r.available).bundle!,
          'en',
        ),
      );
      await tester.pumpWidget(app!);
      await until(
        () => find
            .byType(application.OpenMuseMobileApplication)
            .evaluate()
            .isNotEmpty,
        'real OpenMuse production boot factory',
      );
      await until(
        () => find.byType(WorkBuddyShell).evaluate().isNotEmpty,
        'normal OpenMuse shell',
      );
      WorkBuddyShell shell() =>
          tester.widget<WorkBuddyShell>(find.byType(WorkBuddyShell));
      await until(
        () => shell().resources != null,
        'actual local resource center',
      );
      final resources = shell().resources!;
      final registry = shell().pluginRegistry!;
      await until(
        () =>
            shell().pluginRegistry!.plugin('io.openmuse/pdf')
                is OpenMusePdfComponent,
        'signed PDF plugin registered in OpenMuse',
      );
      const prefix = 'packages/openmuse_pdf_component/assets/acceptance/';
      final manifest =
          jsonDecode(await rootBundle.loadString('${prefix}manifest.json'))
              as Map;
      final cycles = <Map<String, Object?>>[];
      final inputs = <Map<String, Object?>>[];
      for (final sample in manifest['cases'] as List) {
        final id = sample['id'] as String;
        final expectedPages = sample['pages'] as int;
        final data = await rootBundle.load('$prefix${sample['file']}');
        final bytes = Uint8List.sublistView(data),
            digest = sha256.convert(Uint8List.sublistView(data)).toString();
        expect(digest, sample['sha256']);
        final name = 'PDF Mobile corpus $id.pdf';
        final record = await resources.documents.create(
          parentRef: 'root',
          name: name,
          mediaType: 'application/pdf',
          bytes: bytes,
          idempotencyKey: 'pdf-mobile-corpus-v1-$id',
          access: resources.hub.access('pdf-application-fixture'),
        );
        final home = find.byKey(const ValueKey('wb-tab-Home'));
        if (home.evaluate().isNotEmpty) {
          await tester.tap(home);
          await tester.pump(const Duration(milliseconds: 300));
        }
        final local = find.byKey(const ValueKey('resource-section-local'));
        await until(
          () => local.hitTestable().evaluate().isNotEmpty,
          'local resources tab visible',
        );
        await tester.tap(local);
        await tester.pump(const Duration(milliseconds: 300));
        final source = find.byKey(
          ValueKey('resource-source-${resources.documents.source.key}'),
        );
        await until(
          () => source.hitTestable().evaluate().isNotEmpty,
          'actual local documents provider',
        );
        await tester.tap(source);
        await until(
          () =>
              resources.controller.selectedSourceKey ==
                  resources.documents.source.key &&
              !resources.controller.loading,
          'Home documents loaded',
        );
        await revealResource(name);
        for (var cycle = 0; cycle < 2; cycle++) {
          final row = find.text(name).hitTestable();
          await until(
            () => row.evaluate().isNotEmpty,
            'PDF file visible in OpenMuse resources',
          );
          await tester.tap(row.first);
          final open = find.byKey(const ValueKey('resource-handler-open'));
          await until(
            () =>
                find.byType(PdfProductShell).evaluate().isNotEmpty ||
                open.evaluate().isNotEmpty,
            'native PDF or standard handler picker',
          );
          if (open.evaluate().isNotEmpty) {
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
            await tester.tap(open);
          }
          await until(
            () => find.byType(PdfProductShell).evaluate().isNotEmpty,
            'real resource editor route',
          );
          await tester.pumpAndSettle(
            const Duration(milliseconds: 100),
            EnginePhase.sendSemanticsUpdate,
            const Duration(seconds: 30),
          );
          final pdfShell = tester.widget<PdfProductShell>(
            find.byType(PdfProductShell),
          );
          expect(pdfShell.pageCount, expectedPages);
          expect(
            pdfShell.isCommandAvailable('pdf.edit.text'),
            isTrue,
            reason:
                'Writable Host sessions now enable text editing; read-only denial is covered by pdf_edit_application_e2e_test.dart',
          );
          final controller = tester
              .widget<PdfViewer>(find.byType(PdfViewer))
              .controller!;
          expect(controller.document, isA<ProductPdfDocument>());
          final rasters = <String>[];
          for (final page in controller.document.pages) {
            expect(page.width, closeTo(sample['width'] as num, 0.01));
            expect(page.height, closeTo(sample['height'] as num, 0.01));
            final raster = await page.render(
              width: 256,
              height: 256,
              fullWidth: 256,
              fullHeight: 256,
            );
            expect(raster, isNotNull);
            expect(raster!.pixels.any((b) => b != 255), isTrue);
            for (final probe in (sample['pixelProbes'] as List? ?? const [])) {
              final x = ((probe['x'] as num) * 256).floor(),
                  y = ((probe['y'] as num) * 256).floor();
              final expected = probe['bgra'] as List;
              for (var channel = 0; channel < 4; channel++) {
                expect(
                  raster.pixels[(y * 256 + x) * 4 + channel],
                  closeTo(expected[channel] as num, probe['tolerance'] as num),
                  reason: '$id ${probe['id']} BGRA channel $channel',
                );
              }
            }
            rasters.add(sha256.convert(raster.pixels).toString());
            raster.dispose();
          }
          final oldZoom = controller.currentZoom;
          await tester.tap(
            find
                .byKey(const ValueKey('pdf-status-zoom-in'))
                .hitTestable()
                .first,
          );
          await tester.pump(const Duration(milliseconds: 400));
          expect(controller.currentZoom, greaterThan(oldZoom));
          final zoomAfter = controller.currentZoom;
          await controller.goToPage(
            pageNumber: expectedPages,
            anchor: PdfPageAnchor.topLeft,
            duration: Duration.zero,
          );
          await tester.pump(const Duration(milliseconds: 500));
          expect(controller.pageNumber, expectedPages);
          await screenshot('openmuse-mobile-$id-cycle-$cycle');
          cycles.add({
            'sample': id,
            'cycle': cycle,
            'pageCount': expectedPages,
            'pageNumber': controller.pageNumber,
            'rasters': rasters,
            'zoomBefore': oldZoom,
            'zoomAfter': zoomAfter,
            'zoomAfterPageNavigation': controller.currentZoom,
          });
          if (cycle == 0) {
            await registry.deactivate('io.openmuse/pdf');
            await until(
              () => find.byType(PdfProductShell).evaluate().isEmpty,
              'PDF withdrawn after plugin deactivation',
            );
            await screenshot('openmuse-mobile-$id-plugin-disabled');
            await registry.activate('io.openmuse/pdf');
            await until(
              () => find.byType(PdfProductShell).evaluate().isNotEmpty,
              'PDF restored after plugin reactivation',
            );
          }

          final back = find.byType(BackButton).hitTestable();
          expect(back, findsWidgets);
          await tester.tap(back.first);
          await until(
            () => find.byType(PdfProductShell).evaluate().isEmpty,
            'normal Back closes PDF route',
          );
        }
        expect(
          cycles[cycles.length - 1]['rasters'],
          cycles[cycles.length - 2]['rasters'],
        );
        final content = await resources.hub
            .provider(record.identity)
            .read(
              record.identity.resource,
              record.version,
              resources.hub.access('pdf-input-integrity'),
            );
        expect(sha256.convert(content.bytes).toString(), digest);
        inputs.add({'id': id, 'sha256': digest, 'inputUnchanged': true});
      }

      Future<void> openNamed(String name) async {
        final home = find.byKey(const ValueKey('wb-tab-Home'));
        if (home.evaluate().isNotEmpty) {
          await tester.tap(home);
          await tester.pump();
        }
        final local = find.byKey(const ValueKey('resource-section-local'));
        await until(
          () => local.hitTestable().evaluate().isNotEmpty,
          'Home local section',
        );
        await tester.tap(local);
        await tester.pump(const Duration(milliseconds: 200));
        final source = find.byKey(
          ValueKey('resource-source-${resources.documents.source.key}'),
        );
        await until(
          () => source.hitTestable().evaluate().isNotEmpty,
          'Home documents source',
        );
        await tester.tap(source);
        await until(
          () =>
              resources.controller.selectedSourceKey ==
                  resources.documents.source.key &&
              !resources.controller.loading,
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

      const invalidName = 'PDF mobile corrupt acceptance.pdf';
      final invalidBytes = Uint8List.fromList(
        utf8.encode('%PDF-1.7\ninvalid-object-tree\n'),
      );
      debugPrint('PDF APPLICATION creating malformed resource');
      final invalidRecord = await resources.documents.create(
        parentRef: 'root',
        name: invalidName,
        mediaType: 'application/pdf',
        bytes: invalidBytes,
        idempotencyKey: 'pdf-mobile-corrupt-v1',
        access: resources.hub.access('pdf-application-error-fixture'),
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
      await screenshot('openmuse-mobile-corrupt-error');
      await tester.tap(find.byType(BackButton).hitTestable().first);
      await until(
        () => find.byType(PdfProductShell).evaluate().isEmpty,
        'close failed PDF',
      );
      final rejectedContent = await resources.hub
          .provider(invalidRecord.identity)
          .read(
            invalidRecord.identity.resource,
            invalidRecord.version,
            resources.hub.access('pdf-error-input-integrity'),
          );
      expect(
        sha256.convert(rejectedContent.bytes),
        sha256.convert(invalidBytes),
      );
      await openNamed('PDF Mobile corpus editable.pdf');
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
      await screenshot('openmuse-mobile-recovered');
      await tester.tap(find.byType(BackButton).hitTestable().first);
      await until(
        () => find.byType(PdfProductShell).evaluate().isEmpty,
        'close recovered PDF',
      );

      binding.reportData = {
        'corruptRejected': true,
        'recoveredAfterCorrupt': true,
        'fullApplication': true,
        'entry':
            'openmuse_mobile production boot factory + actual Home resource UI',
        'firstRunConsent':
            'not exercised; boot factory used without modifying user consent state',
        'pluginId': 'io.openmuse/pdf',
        'resourceCenterUi': true,
        'nativeProductDocument': true,
        'pluginDeactivateReactivate': true,
        'inputs': inputs,
        'corpusCases': inputs.length,
        'zoomThroughUi': true,
        'inputUnchanged': true,
        'cycles': cycles,
        'milestones': milestones,
      };
    },
    timeout: const Timeout(Duration(minutes: 12)),
  );
}
