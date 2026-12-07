import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:openmuse_host/openmuse_host_desktop_composition.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:path/path.dart' as p;
import 'word_product_plugin.dart';
import 'pdf_product_plugin.dart';
import 'spreadsheet_product_plugin.dart';
import 'pdf_generated_document_port.dart';

/// Explicit native composition; the standard Desktop Host does not import it.
final class NativeOfficeAssembly implements DesktopPluginAssembly {
  NativeOfficeAssembly(this.context);
  final DesktopPluginAssemblyContext context;
  OpenMusePluginRegistry get registry => context.registry;
  McpRegistryMarket get receiptMarket => context.receipts;
  OpenMuseLocalSettings get settings => context.settings;
  LocalWorkspaceController get controller => context.workspace;
  Future<void> openGeneratedPdfDocument(String path) =>
      openGeneratedPdfInWorkspace(controller, path);
  @override
  Set<String> get pluginIds => const {
    wordProductId,
    pdfProductId,
    spreadsheetProductId,
  };
  late final bundledWordRoot = Directory(
    p.normalize(
      p.join(
        p.dirname(Platform.resolvedExecutable),
        '../Resources/openmuse/word-product',
      ),
    ),
  );
  late final bundledWordIdentity = File(
    p.join(bundledWordRoot.path, 'identity.json'),
  );
  late final bundledWordKey = File(p.join(bundledWordRoot.path, 'public.pem'));
  late final bundledPdfRoot = Directory(
    p.normalize(
      p.join(
        p.dirname(Platform.resolvedExecutable),
        '../Resources/openmuse/pdf-product',
      ),
    ),
  );
  late final bundledPdfIdentity = File(
    p.join(bundledPdfRoot.path, 'identity.json'),
  );
  late final bundledPdfKey = File(p.join(bundledPdfRoot.path, 'public.pem'));
  late final bundledSpreadsheetRoot = Directory(
    p.normalize(
      p.join(
        p.dirname(Platform.resolvedExecutable),
        '../Resources/openmuse/spreadsheet-product',
      ),
    ),
  );
  late final bundledSpreadsheetIdentity = File(
    p.join(bundledSpreadsheetRoot.path, 'identity.json'),
  );
  late final bundledSpreadsheetKey = File(
    p.join(bundledSpreadsheetRoot.path, 'public.pem'),
  );

  @override
  Future<void> registerInstalled(McpMarketEntry entry) async {
    final existing = registry.plugin(entry.name);
    if (entry.name == wordProductId) {
      final keyPath =
          (kDebugMode ? Platform.environment['WORD_STACK_PUBLIC_KEY'] : null) ??
          Platform.environment['OPENMUSE_WORD_PRODUCT_PUBLIC_KEY'] ??
          (await bundledWordKey.exists() ? bundledWordKey.path : null);
      final bundledIdentity = await bundledWordIdentity.exists()
          ? jsonDecode(await bundledWordIdentity.readAsString()) as Map
          : null;
      final keyId =
          (kDebugMode ? Platform.environment['WORD_STACK_KEY_ID'] : null) ??
          Platform.environment['OPENMUSE_WORD_PRODUCT_KEY_ID'] ??
          bundledIdentity?['keyId'] as String?;
      if (keyPath == null || keyId == null) {
        debugPrint('Word product trust key unavailable; editor not registered');
        return;
      }
      final word = await OpenMuseWordProductPlugin.load(
        entry: entry,
        installedDirectory: receiptMarket.directoryFor(entry),
        trustedPublicKeyPem: await File(keyPath).readAsString(),
        expectedKeyId: keyId,
      );
      if (existing != null) await registry.uninstall(entry.name);
      registry.install(word);
      return;
    }
    if (entry.name == pdfProductId) {
      final keyPath =
          Platform.environment['OPENMUSE_PDF_PRODUCT_PUBLIC_KEY'] ??
          (await bundledPdfKey.exists() ? bundledPdfKey.path : null);
      final identity = await bundledPdfIdentity.exists()
          ? jsonDecode(await bundledPdfIdentity.readAsString()) as Map
          : null;
      final keyId =
          Platform.environment['OPENMUSE_PDF_PRODUCT_KEY_ID'] ??
          identity?['keyId'] as String?;
      if (keyPath == null || keyId == null) {
        debugPrint('PDF product trust key unavailable; editor not registered');
        return;
      }
      final pdf = await OpenMusePdfProductPlugin.load(
        entry: entry,
        installedDirectory: receiptMarket.directoryFor(entry),
        trustedPublicKeyPem: await File(keyPath).readAsString(),
        expectedKeyId: keyId,
        settings: settings,
        openGeneratedDocument: openGeneratedPdfDocument,
      );
      if (existing != null) await registry.uninstall(entry.name);
      registry.install(pdf);
      await registry.activate(pdf.descriptor.id);
      return;
    }
    if (entry.name == spreadsheetProductId) {
      final keyPath =
          Platform.environment['OPENMUSE_SPREADSHEET_PRODUCT_PUBLIC_KEY'] ??
          (await bundledSpreadsheetKey.exists()
              ? bundledSpreadsheetKey.path
              : null);
      final identity = await bundledSpreadsheetIdentity.exists()
          ? jsonDecode(await bundledSpreadsheetIdentity.readAsString()) as Map
          : null;
      final keyId =
          Platform.environment['OPENMUSE_SPREADSHEET_PRODUCT_KEY_ID'] ??
          identity?['keyId'] as String?;
      if (keyPath == null || keyId == null) {
        debugPrint(
          'Spreadsheet product trust key unavailable; editor not registered',
        );
        return;
      }
      final spreadsheet = await OpenMuseSpreadsheetProductPlugin.load(
        entry: entry,
        installedDirectory: receiptMarket.directoryFor(entry),
        trustedPublicKeyPem: await File(keyPath).readAsString(),
        expectedKeyId: keyId,
      );
      if (existing != null) await registry.uninstall(entry.name);
      registry.install(spreadsheet);
      return;
    }
    throw UnsupportedError('Unknown native product');
  }

  @override
  Future<void> restoreBundled() async {
    if (registry.plugin(wordProductId) == null &&
        await bundledWordIdentity.exists() &&
        await bundledWordKey.exists()) {
      try {
        final identity =
            jsonDecode(await bundledWordIdentity.readAsString()) as Map;
        registry.install(
          await OpenMuseWordProductPlugin.loadBundled(
            bundleFile: File(p.join(bundledWordRoot.path, 'word.mcpb')),
            trustedPublicKeyPem: await bundledWordKey.readAsString(),
            expectedKeyId: identity['keyId'] as String,
            expectedVersion: identity['version'] as String,
          ),
        );
      } catch (error) {
        debugPrint('Bundled Word product registration failed: $error');
      }
    }
    if (registry.plugin(pdfProductId) == null &&
        await bundledPdfIdentity.exists() &&
        await bundledPdfKey.exists()) {
      try {
        final identity =
            jsonDecode(await bundledPdfIdentity.readAsString()) as Map;
        final pdf = await OpenMusePdfProductPlugin.loadBundled(
          bundleFile: File(p.join(bundledPdfRoot.path, 'pdf.mcpb')),
          trustedPublicKeyPem: await bundledPdfKey.readAsString(),
          expectedKeyId: identity['keyId'] as String,
          expectedVersion: identity['version'] as String,
          settings: settings,
          openGeneratedDocument: openGeneratedPdfDocument,
        );
        registry.install(pdf);
        await registry.activate(pdf.descriptor.id);
      } catch (error) {
        debugPrint('Bundled PDF product registration failed: $error');
      }
    }
    if (registry.plugin(spreadsheetProductId) == null &&
        await bundledSpreadsheetIdentity.exists() &&
        await bundledSpreadsheetKey.exists()) {
      try {
        final identity =
            jsonDecode(await bundledSpreadsheetIdentity.readAsString()) as Map;
        registry.install(
          await OpenMuseSpreadsheetProductPlugin.loadBundled(
            bundleFile: File(
              p.join(bundledSpreadsheetRoot.path, 'spreadsheet.mcpb'),
            ),
            trustedPublicKeyPem: await bundledSpreadsheetKey.readAsString(),
            expectedKeyId: identity['keyId'] as String,
            expectedVersion: identity['version'] as String,
          ),
        );
      } catch (error) {
        debugPrint('Bundled Spreadsheet product registration failed: $error');
      }
    }
    final supportOverride = kDebugMode
        ? Platform.environment['OPENMUSE_E2E_SUPPORT_DIR']
        : null;
    final wordE2eDocument = kDebugMode && supportOverride != null
        ? Platform.environment['OPENMUSE_E2E_OPEN_DOCX']
        : null;
    if (wordE2eDocument != null) {
      final document = File(wordE2eDocument).absolute;
      if (await document.exists() && registry.plugin(wordProductId) != null) {
        controller.openResource(
          OpenMuseResource(
            uri: document.uri,
            displayName: p.basename(document.path),
            mediaType: wordDocxMediaType,
          ),
        );
      }
    }
    final pdfE2eDocument = kDebugMode && supportOverride != null
        ? Platform.environment['OPENMUSE_E2E_OPEN_PDF']
        : null;
    if (pdfE2eDocument != null) {
      final document = File(pdfE2eDocument).absolute;
      if (await document.exists() && registry.plugin(pdfProductId) != null) {
        controller.openResource(
          OpenMuseResource(
            uri: document.uri,
            displayName: p.basename(document.path),
            mediaType: 'application/pdf',
          ),
        );
      }
    }
    final spreadsheetE2eDocument = kDebugMode && supportOverride != null
        ? Platform.environment['OPENMUSE_E2E_OPEN_XLSX']
        : null;
    if (spreadsheetE2eDocument != null) {
      final document = File(spreadsheetE2eDocument).absolute;
      if (await document.exists() &&
          registry.plugin(spreadsheetProductId) != null) {
        controller.openResource(
          OpenMuseResource(
            uri: document.uri,
            displayName: p.basename(document.path),
            mediaType:
                'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
          ),
        );
      }
    }
  }
}
