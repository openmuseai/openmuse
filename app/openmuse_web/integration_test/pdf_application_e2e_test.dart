import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:openmuse_web/main.dart' as application;
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';
import 'package:pdf_rebuild_flutter/product_pdf_document.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:crypto/crypto.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Actual OpenMuse Web imports, renders and reopens signed PDF',
    (tester) async {
      Future<void> until(bool Function() ready, String step) async {
        for (var i = 0; i < 900; i++) {
          await tester.pump(const Duration(milliseconds: 100));
          if (ready()) return;
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
        }
        fail('Timed out: $step');
      }

      final release = await tester.runAsync(loadInstalledRelease);
      final app = await tester.runAsync(
        () => application.bootOpenMuseWeb(
          release!.regions.firstWhere((r) => r.available).bundle!,
          'en',
        ),
      );
      await tester.pumpWidget(app!);
      await until(
        () => find.byType(application.OpenMuseWebApp).evaluate().isNotEmpty,
        'actual application boot',
      );
      await until(
        () => find
            .byKey(const ValueKey('web-open-local-pdf'))
            .evaluate()
            .isNotEmpty,
        'production local PDF entry',
      );
      final dynamic state = tester.state(
        find.byType(application.OpenMuseWebApp),
      );
      const prefix = 'packages/openmuse_pdf_component/assets/acceptance/';
      final manifest = jsonDecode(
        await rootBundle.loadString('${prefix}manifest.json'),
      );
      final cycles = <Map<String, Object?>>[];
      for (final sample in manifest['cases']) {
        final data = await rootBundle.load('$prefix${sample['file']}');
        final bytes = data.buffer.asUint8List(
          data.offsetInBytes,
          data.lengthInBytes,
        );
        expect(sha256.convert(bytes).toString(), sample['sha256']);
        final hashes = <List<String>>[];
        for (var cycle = 0; cycle < 2; cycle++) {
          unawaited(
            Future<void>.sync(
              () => state.openLocalPdf(bytes, '${sample['id']}.pdf'),
            ),
          );
          await until(
            () => find.byType(PdfViewer).evaluate().isNotEmpty,
            'PDF native WASM route',
          );
          await tester.pumpAndSettle(const Duration(milliseconds: 100));
          final controller = tester
              .widget<PdfViewer>(find.byType(PdfViewer))
              .controller!;
          expect(controller.document, isA<ProductPdfDocument>());
          expect(controller.document.pages.length, sample['pages']);
          final rasters = <String>[];
          for (final page in controller.document.pages) {
            expect(page.width, closeTo(sample['width'], .01));
            expect(page.height, closeTo(sample['height'], .01));
            final image = await page.render(
              width: 256,
              height: 256,
              fullWidth: 256,
              fullHeight: 256,
            );
            expect(image, isNotNull);
            for (final probe in sample['pixelProbes'] ?? []) {
              final x = (probe['x'] * 256).floor() as int,
                  y = (probe['y'] * 256).floor() as int;
              for (var c = 0; c < 4; c++) {
                expect(
                  image!.pixels[(y * 256 + x) * 4 + c],
                  closeTo(probe['bgra'][c], probe['tolerance']),
                );
              }
            }
            rasters.add(sha256.convert(image!.pixels).toString());
            image.dispose();
          }
          final zoom = controller.currentZoom;
          await tester.tap(
            find
                .byKey(const ValueKey('pdf-status-zoom-in'))
                .hitTestable()
                .first,
          );
          await tester.pump(const Duration(milliseconds: 400));
          expect(controller.currentZoom, greaterThan(zoom));
          cycles.add({
            'sample': sample['id'],
            'cycle': cycle,
            'rasters': rasters,
            'nativeProductDocument': true,
          });
          if (cycle == 0 && const ['graphics', 'form-appearance', 'reading-navigation'].contains(sample['id'])) {
            await tester.tap(find.byKey(const ValueKey('pdf-control-home-fitPage')).hitTestable().first);
            await tester.pump(const Duration(milliseconds: 500));
            await binding.takeScreenshot('openmuse-web-${sample['id']}');
          }
          hashes.add(rasters);
          await tester.tap(find.byType(BackButton).first);
          await until(
            () => find.byType(PdfViewer).evaluate().isEmpty,
            'close application PDF route',
          );
        }
        expect(hashes[0], hashes[1]);
        expect(sha256.convert(bytes).toString(), sample['sha256']);
      }
      binding.reportData = {
        'platform': 'web',
        'fullApplication': true,
        'entry':
            'production boot factory + local import port and real application route',
        'osChooserAutomated': false,
        'pluginId': 'io.openmuse/pdf',
        'nativeProductDocument': true,
        'cycles': cycles,
        'inputUnchanged': true,
        'status': 'passed',
      };
    },
    timeout: const Timeout(Duration(minutes: 12)),
  );
}
