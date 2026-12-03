import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:openmuse_mobile/main.dart' as application;
import 'package:openmuse_mobile/workbuddy/workbuddy_shell.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';
import 'package:openmuse_resource_center_host/openmuse_resource_center_host.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:openmuse_pdf_component/openmuse_pdf_component.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf_rebuild_flutter/main.dart' show PdfWorkspace;
import 'package:pdf_rebuild_flutter/pdf_product_chrome.dart';
import 'package:pdf_rebuild_flutter/pdf_document_status.dart';
import 'package:pdf_rebuild_flutter/product_pdf_document.dart';
import 'package:pdfrx/pdfrx.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  if (const bool.fromEnvironment('PDF_NATIVE_IME')) {
    // XCTest/UiAutomation request native accessibility midway through the test.
    // Establish the platform semantics handle before the test records its baseline.
    binding.platformDispatcher.semanticsEnabledTestValue = true;
  }
  final errors = <String>[];
  final previous = reportTestException;
  reportTestException = (details, description) {
    errors.add(details.exceptionAsString());
    previous(details, description);
  };
  unawaited(
    binding.allTestsPassed.future.then((passed) async {
      final support = await getApplicationSupportDirectory();
      await File('${support.path}/pdf-edit-result.json').writeAsString(
        jsonEncode({
          'profile': 'openmuse-pdf-edit-application-e2e/1',
          'platform': Platform.operatingSystem,
          'passed': passed,
          'errors': errors,
          'tests': binding.results.map((k, v) => MapEntry(k, v.toString())),
          'report': binding.reportData,
        }),
        flush: true,
      );
    }),
  );
  testWidgets('OpenMuse actual application editable PDF persistence and safety', (
    tester,
  ) async {
    final checks = <String>[];
    binding.reportData = {
      'checks': checks,
      'inputMethod':
          'Flutter test text-state injection; native OS IME composition not covered',
    };
    Future<void> until(
      bool Function() ready,
      String step, {
      int seconds = 90,
    }) async {
      debugPrint('PDF EDIT waiting: $step');
      final end = DateTime.now().add(Duration(seconds: seconds));
      while (!ready() && DateTime.now().isBefore(end)) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
      }
      expect(ready(), isTrue, reason: step);
      checks.add(step);
      debugPrint('PDF EDIT ready: $step');
    }

    final support = await getApplicationSupportDirectory();
    Future<void> screenshot(String name) async {
      await tester.pump(const Duration(milliseconds: 500));
      if (Platform.isIOS) {
        final dir = Directory('${support.path}/pdf-edit-evidence');
        await dir.create(recursive: true);
        final bytes = await binding.takeScreenshot(name);
        await File('${dir.path}/$name.png').writeAsBytes(bytes, flush: true);
      } else {
        final release = File('${support.path}/pdf-edit-release-$name');
        if (await release.exists()) await release.delete();
        await File(
          '${support.path}/pdf-edit-stage',
        ).writeAsString(name, flush: true);
        await until(release.existsSync, 'device screenshot $name', seconds: 60);
      }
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
      () => find.byType(WorkBuddyShell).evaluate().isNotEmpty,
      'complete OpenMuse production shell',
    );
    WorkBuddyShell host() =>
        tester.widget<WorkBuddyShell>(find.byType(WorkBuddyShell));
    await until(
      () => host().resources != null,
      'actual local resource provider',
    );
    final resources = host().resources!;
    await until(
      () =>
          host().pluginRegistry!.plugin('io.openmuse/pdf')
              is OpenMusePdfComponent,
      'signed PDF component in actual app',
    );
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final marker = stamp % 10000;
    final data = await rootBundle.load(
      'packages/openmuse_pdf_component/assets/acceptance/editable.pdf',
    );
    final originalBytes = Uint8List.sublistView(data);
    final record = await resources.documents.create(
      parentRef: 'root',
      name: 'PDF editable $stamp.pdf',
      mediaType: 'application/pdf',
      bytes: originalBytes,
      idempotencyKey: 'pdf-edit-$stamp',
      access: resources.hub.access('pdf-edit-fixture'),
    );
    PdfProductShell shell() =>
        tester.widget<PdfProductShell>(find.byType(PdfProductShell));
    PdfViewerController viewer() =>
        tester.widget<PdfViewer>(find.byType(PdfViewer)).controller!;
    ProductPdfDocument document() => viewer().document as ProductPdfDocument;
    ResourceEditorSession session() => ResourceEditorSessionScope.maybeOf(
      tester.element(find.byType(PdfWorkspace)),
    )!;
    Future<void> open(ResourceRecord target, {bool readOnly = false}) async {
      final home = find.byKey(const ValueKey('wb-tab-Home'));
      if (home.hitTestable().evaluate().isNotEmpty) {
        await tester.tap(home);
        await tester.pump(const Duration(milliseconds: 300));
      }
      final local = find.byKey(const ValueKey('resource-section-local'));
      await until(
        () => local.hitTestable().evaluate().isNotEmpty,
        'Home local section',
      );
      await tester.tap(local);
      await tester.pump(const Duration(milliseconds: 300));
      final source = find.byKey(
        ValueKey('resource-source-${resources.documents.source.key}'),
      );
      await until(
        () => source.hitTestable().evaluate().isNotEmpty,
        'Host documents source',
      );
      await tester.tap(source);
      await until(
        () =>
            resources.controller.selectedSourceKey ==
                resources.documents.source.key &&
            !resources.controller.loading,
        'Host documents loaded',
      );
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
      tester.state<ScrollableState>(scroller).position.jumpTo(0);
      await tester.pump(const Duration(milliseconds: 300));
      final row = find.text(target.name);
      await tester.scrollUntilVisible(
        row,
        240,
        scrollable: scroller,
        maxScrolls: 60,
      );
      await tester.ensureVisible(row);
      await tester.pump(const Duration(milliseconds: 400));
      if (readOnly) {
        // Exercise the actual Host policy route, without granting edit authority.
        unawaited(
          openResourcePage(
            tester.element(row),
            resources.controller,
            target.reference(),
            readOnly: true,
          ),
        );
      } else {
        await tester.tap(row.hitTestable().first);
      }
      final picker = find.byKey(const ValueKey('resource-handler-open'));
      await until(
        () =>
            find.byType(PdfProductShell).evaluate().isNotEmpty ||
            picker.evaluate().isNotEmpty,
        'normal handler resolution',
      );
      if (picker.evaluate().isNotEmpty) {
        final choice = find.byWidgetPredicate(
          (w) =>
              w.key is ValueKey<String> &&
              (w.key! as ValueKey<String>).value.startsWith(
                'resource-handler-',
              ) &&
              (w.key! as ValueKey<String>).value.contains('io.openmuse/pdf'),
        );
        await tester.tap(choice);
        await tester.pump();
        await tester.tap(picker);
      }
      await until(
        () => find.byType(PdfViewer).evaluate().isNotEmpty && viewer().isReady,
        'native PDF viewer opened',
      );
      expect(document(), isA<ProductPdfDocument>());
      await tester.pump(const Duration(milliseconds: 600));
    }

    Future<void> back() async {
      final button = find.byType(BackButton).hitTestable();
      expect(button, findsWidgets);
      await tester.tap(button.first);
      await tester.pump();
    }

    Future<void> closed() => until(
      () => find.byType(PdfProductShell).evaluate().isEmpty,
      'normal Host PDF route closed',
    );
    Future<void> edit(String value) async {
      final domain = find.byKey(const ValueKey('pdf-edit-domain-0'));
      if (domain.evaluate().isEmpty) {
        final tab = find.byKey(const ValueKey('pdf-tab-edit'));
        await tester.ensureVisible(tab);
        await tester.tap(tab);
        await tester.pump(const Duration(milliseconds: 300));
        final control = find.byKey(const ValueKey('pdf-control-edit-editText'));
        await tester.ensureVisible(control);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(control.hitTestable().first);
      }
      await until(
        () => domain.evaluate().isNotEmpty,
        'native editable text domain',
      );
      await tester.tapAt(tester.getRect(domain).center);
      final input = find.byKey(const ValueKey('pdf-inline-editor'));
      await until(
        () => input.evaluate().isNotEmpty,
        'product inline text editor',
      );
      await tester.enterText(input, value);
      final workspace = tester.widget<PdfWorkspace>(find.byType(PdfWorkspace));
      var done = false;
      final flush = workspace.controller!.flushPendingChanges().then(
        (_) => done = true,
      );
      await until(() => done, 'native edit flushed');
      await flush;
      expect(
        (await document().backend.readPageText(
          0,
        )).text.replaceAll(RegExp(r'\s+'), ' '),
        contains(value),
      );
      expect(session().dirty, isTrue);
    }

    const nativeIme = bool.fromEnvironment('PDF_NATIVE_IME');
    if (!nativeIme) {
      tester.testTextInput.register();
      addTearDown(tester.testTextInput.unregister);
    }
    await open(record);
    expect(session().allowEditing, isTrue);
    expect(shell().isCommandAvailable('pdf.edit.text'), isTrue);
    final raw = (await document().pages.first.loadText())!;
    final glyph = viewer().calcRectForRectInsidePage(
      pageNumber: 1,
      rect: raw.charRects[2],
    );
    final point =
        tester.getTopLeft(find.byType(PdfViewer)) +
        viewer().documentToLocal(glyph.center);
    await tester.longPressAt(point);
    await until(
      () => viewer().textSelectionDelegate.hasSelectedText,
      'actual long press selects PDF word',
    );
    final selected = await viewer().textSelectionDelegate.getSelectedText();
    expect(selected.trim(), 'Editable');
    expect(await viewer().textSelectionDelegate.copyTextSelection(), isTrue);
    expect(
      (await Clipboard.getData(Clipboard.kTextPlain))!.text!.trim(),
      'Editable',
    );
    await screenshot('selection');
    await viewer().textSelectionDelegate.clearTextSelection();
    if (nativeIme) {
      binding.reportData!['inputMethod'] =
          'Actual system Pinyin keyboard touches; no TestTextInput registration or editing-value injection';
      final tab = find.byKey(const ValueKey('pdf-tab-edit'));
      await tester.ensureVisible(tab);
      await tester.tap(tab);
      await tester.pump(const Duration(milliseconds: 300));
      final control = find.byKey(const ValueKey('pdf-control-edit-editText'));
      await tester.ensureVisible(control);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(control);
      final domain = find.byKey(const ValueKey('pdf-edit-domain-0'));
      await until(
        () => domain.evaluate().isNotEmpty,
        'native IME editable domain',
      );
      await tester.tapAt(tester.getRect(domain).center);
      final input = find.byKey(const ValueKey('pdf-inline-editor'));
      await until(
        () => input.evaluate().isNotEmpty,
        'native IME input focused',
      );
      await tester.showKeyboard(input);
      await tester.pump(const Duration(milliseconds: 500));
      final textController = tester.widget<TextField>(input).controller!;
      final imeBackend = document().backend;
      final baseline = (await imeBackend.readPageText(0)).text;
      final events = <Map<String, Object?>>[];
      binding.reportData!['platformEditingEvents'] = events;
      final composingNativeText = <String>[];
      void recordPlatformValue() {
        final value = textController.value;
        debugPrint(
          'PDF_NATIVE_IME_VALUE=${jsonEncode({'text': value.text, 'start': value.composing.start, 'end': value.composing.end})}',
        );
        events.add({
          'text': value.text,
          'composingStart': value.composing.start,
          'composingEnd': value.composing.end,
        });
        if (value.composing.isValid && !value.composing.isCollapsed) {
          unawaited(
            imeBackend
                .readPageText(0)
                .then((page) => composingNativeText.add(page.text)),
          );
        }
      }

      textController.addListener(recordPlatformValue);
      addTearDown(() {
        if (input.evaluate().isNotEmpty) {
          textController.removeListener(recordPlatformValue);
        }
      });
      Future<void> stage(String value) async {
        await File(
          '${support.path}/pdf-native-ime-stage',
        ).writeAsString(value, flush: true);
        debugPrint('PDF_NATIVE_IME_STAGE=$value');
      }

      await stage('ready');
      const internalPreedit = bool.fromEnvironment(
        'PDF_NATIVE_IME_INTERNAL_PREEDIT',
      );
      if (internalPreedit) {
        final preedit = File('${support.path}/pdf-native-ime-preedit-ready');
        if (preedit.existsSync()) preedit.deleteSync();
        await until(
          preedit.existsSync,
          'native IME candidate window verified by UiAutomation',
          seconds: 240,
        );
        expect(
          (await imeBackend.readPageText(0)).text,
          baseline,
          reason:
              'IME-internal Pinyin must not mutate the PDF before candidate selection',
        );
        expect(
          events,
          isEmpty,
          reason:
              'This IME mode manages preedit internally and sends only confirmed text',
        );
      } else {
        await until(
          () => composingNativeText.isNotEmpty,
          'native keyboard emits live composing range',
          seconds: 240,
        );
        expect(
          composingNativeText.every((text) => text == baseline),
          isTrue,
          reason: 'uncommitted Pinyin must not mutate the PDF',
        );
      }
      await screenshot('native-ime-composing');
      await stage('composing-verified');
      await until(
        () =>
            textController.text.contains('中文') &&
            (!textController.value.composing.isValid ||
                textController.value.composing.isCollapsed),
        'system candidate commits Chinese text',
        seconds: 240,
      );
      final workspace = tester.widget<PdfWorkspace>(find.byType(PdfWorkspace));
      var flushed = false;
      final flush = workspace.controller!.flushPendingChanges().then(
        (_) => flushed = true,
      );
      await until(() => flushed, 'native Chinese edit flushed');
      await flush;
      expect((await document().backend.readPageText(0)).text, contains('中文'));
      expect(session().dirty, isTrue);
      await tester.tap(find.byKey(const ValueKey('pdf-quick-undo')));
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        (await document().backend.readPageText(0)).text,
        baseline,
        reason: 'composition is a single undo operation',
      );
      expect(document().backend.edit.canUndo, isFalse);
      await tester.tap(find.byKey(const ValueKey('pdf-quick-redo')));
      await tester.pump(const Duration(milliseconds: 400));
      expect((await document().backend.readPageText(0)).text, contains('中文'));
      await tester.tap(find.byKey(const ValueKey('pdf-quick-save')));
      await until(
        () =>
            !session().dirty &&
            shell().documentStatus.copySavePhase == PdfCopySavePhase.saved,
        'native IME original save succeeds',
      );
      final saved = session().record;
      await screenshot('native-ime-save-success');
      textController.removeListener(recordPlatformValue);
      await back();
      await closed();
      await open(saved);
      expect((await document().backend.readPageText(0)).text, contains('中文'));
      await screenshot('native-ime-reopen-success');
      binding.reportData!.addAll({
        'nativeIme': true,
        'imeInternalPreedit': internalPreedit,
        'composingRangeObserved': composingNativeText.isNotEmpty,
        'platformEditingEvents': events,
        'compositionDeferredNativeMutation': true,
        'oneUndoPerComposition': true,
        'actualHostCommit': true,
        'reopenedChineseText': true,
        'resource': saved.identity.resource,
      });
      await back();
      await closed();
      await stage('complete');
      return;
    }
    await edit('OMsave-$marker');
    await tester.tap(
      find.byKey(const ValueKey('pdf-quick-undo')).hitTestable().first,
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      (await document().backend.readPageText(
        0,
      )).text.replaceAll(RegExp(r'\s+'), ' '),
      isNot(contains('OMsave-$marker')),
    );
    await tester.tap(
      find.byKey(const ValueKey('pdf-quick-redo')).hitTestable().first,
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      (await document().backend.readPageText(
        0,
      )).text.replaceAll(RegExp(r'\s+'), ' '),
      contains('OMsave-$marker'),
    );
    await tester.tap(
      find.byKey(const ValueKey('pdf-quick-save')).hitTestable().first,
    );
    await until(
      () =>
          !session().dirty &&
          shell().documentStatus.copySavePhase == PdfCopySavePhase.saved,
      'Host original commit completed',
    );
    final saved = session().record;
    expect(saved.version, isNot(record.version));
    final savedBytes = (await resources.documents.read(
      saved.identity.resource,
      saved.version,
      resources.hub.access('pdf-edit-readback'),
    )).bytes;
    expect(sha256.convert(savedBytes), isNot(sha256.convert(originalBytes)));
    await screenshot('saved');
    await back();
    await closed();
    await open(saved);
    expect(
      (await document().backend.readPageText(
        0,
      )).text.replaceAll(RegExp(r'\s+'), ' '),
      contains('OMsave-$marker'),
    );
    checks.add('saved bytes survive close and reopen');
    await edit('OMclose-$marker');
    await back();
    await until(
      () =>
          find.byKey(const ValueKey('pdf-close-cancel')).evaluate().isNotEmpty,
      'product unsaved close choices',
    );
    await tester.tap(find.byKey(const ValueKey('pdf-close-cancel')));
    await tester.pump();
    expect(session().dirty, isTrue);
    expect(
      (await document().backend.readPageText(
        0,
      )).text.replaceAll(RegExp(r'\s+'), ' '),
      contains('OMclose-$marker'),
    );
    await back();
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('pdf-close-save')));
    await closed();
    final second = await resources.documents.describe(
      record.identity.resource,
      resources.hub.access('pdf-edit-readback'),
    );
    await open(second);
    expect(
      (await document().backend.readPageText(
        0,
      )).text.replaceAll(RegExp(r'\s+'), ' '),
      contains('OMclose-$marker'),
    );
    checks.add('Cancel retains input and close Save persists');
    await edit('OMcopy-$marker');
    final newer = await resources.documents.commit(
      second.identity.resource,
      second.version,
      savedBytes,
      'pdf-conflict-$stamp',
      resources.hub.access('pdf-edit-concurrent-fixture'),
    );
    await tester.tap(
      find.byKey(const ValueKey('pdf-quick-save')).hitTestable().first,
    );
    await until(
      () => shell().documentStatus.copySavePhase == PdfCopySavePhase.failed,
      'real provider revision conflict surfaces',
    );
    expect(session().dirty, isTrue);
    expect(
      (await document().backend.readPageText(
        0,
      )).text.replaceAll(RegExp(r'\s+'), ' '),
      contains('OMcopy-$marker'),
    );
    final remote = await resources.documents.read(
      newer.identity.resource,
      null,
      resources.hub.access('pdf-edit-readback'),
    );
    expect(remote.bytes, orderedEquals(savedBytes));
    await screenshot('conflict-retains-edit');
    await tester.tap(
      find.byKey(const ValueKey('pdf-quick-saveCopy')).hitTestable().first,
    );
    await until(
      () => shell().documentStatus.copySavePhase == PdfCopySavePhase.saved,
      'Host creates PDF copy',
    );
    expect(
      session().dirty,
      isTrue,
      reason: 'copy must not checkpoint original',
    );
    final listing = await resources.documents.list(
      'root',
      resources.hub.access('pdf-edit-readback'),
    );
    final copy = listing.entries
        .map((e) => e.resource)
        .whereType<ResourceRecord>()
        .singleWhere((r) => r.name.startsWith('PDF editable $stamp-copy-'));
    expect(copy.identity, isNot(record.identity));
    await back();
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('pdf-close-discard')));
    await closed();
    await open(copy);
    expect(
      (await document().backend.readPageText(
        0,
      )).text.replaceAll(RegExp(r'\s+'), ' '),
      contains('OMcopy-$marker'),
    );
    await screenshot('copy-reopened');
    await back();
    await closed();
    await open(newer, readOnly: true);
    expect(session().allowEditing, isFalse);
    expect(shell().isCommandAvailable('pdf.edit.text'), isFalse);
    expect(shell().isCommandAvailable('pdf.file.save'), isFalse);
    expect(() => session().enterEditing(), throwsA(isA<ResourceFailure>()));
    await screenshot('read-only-policy');
    await back();
    await closed();
    binding.reportData!.addAll({
      'resource': record.identity.resource,
      'copy': copy.identity.resource,
      'inputSha256': sha256.convert(originalBytes).toString(),
      'savedSha256': sha256.convert(savedBytes).toString(),
      'copySha256': sha256
          .convert(
            (await resources.documents.read(
              copy.identity.resource,
              copy.version,
              resources.hub.access('pdf-copy-readback'),
            )).bytes,
          )
          .toString(),
      'actualHostCommit': true,
      'conflictProtected': true,
      'copyPreservesOriginalDirty': true,
    });
  });
}
