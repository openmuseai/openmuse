import 'dart:convert';
import 'package:flutter/services.dart';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:openmuse_pdf_product/openmuse_pdf_product.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:pdf_rebuild_flutter/main.dart' show PdfWorkspace;

/// Optional compiled application contribution. Resource authority stays in Host.
final class OpenMusePdfComponent extends ChangeNotifier
    implements OpenMusePlugin, OpenMuseResourceHandlerContributor {
  OpenMusePdfComponent(this.snapshot, {this.openExternalLink});
  final Future<void> Function(Uri)? openExternalLink;
  final VerifiedPdfProduct snapshot;
  bool _active = false;
  static Future<OpenMusePdfComponent> loadBundled({
    Future<void> Function(Uri)? openExternalLink,
  }) async {
    const prefix = 'packages/openmuse_pdf_component/assets/pdf_product/';
    final identity = jsonDecode(
      await rootBundle.loadString('${prefix}identity.json'),
    );
    final bundle = await rootBundle.load('${prefix}pdf.mcpb');
    final product = await VerifiedPdfProduct.loadBundle(
      bundle: Uint8List.sublistView(bundle),
      trustedPublicKeyPem: await rootBundle.loadString('${prefix}public.pem'),
      expectedKeyId: identity['keyId'],
      expectedVersion: identity['version'],
    );
    return OpenMusePdfComponent(product, openExternalLink: openExternalLink);
  }

  @override
  OpenMusePluginDescriptor get descriptor => OpenMusePluginDescriptor(
    id: 'io.openmuse/pdf',
    name: 'PDF',
    version: snapshot.product['version'] as String,
    runtime: OpenMusePluginRuntime.builtIn,
    activationEvents: const ['onFileType:pdf'],
    permissions: const {'filesystem.workspace.read'},
    editors: const [
      OpenMuseEditorContribution(
        id: 'io.openmuse/pdf.native',
        extensions: {'pdf'},
        mediaTypes: {'application/pdf'},
        priority: 110,
      ),
    ],
  );
  @override
  List<ResourceHandlerSpec> get resourceHandlers => [
    ResourceHandlerSpec(
      id: 'io.openmuse/pdf.resource',
      title: 'PDF',
      mediaTypes: const {'application/pdf'},
      extensions: const {'pdf'},
      editable: false,
      priority: 110,
    ),
  ];
  @override
  Future<bool> probeResource(
    ResourceRecord record,
    ResourceOpenIntent intent,
  ) async =>
      _active &&
      intent == ResourceOpenIntent.view &&
      resourceHandlers.single.accepts(record);
  Widget _surface(Uint8List bytes, String name) => ListenableBuilder(
    listenable: this,
    builder: (context, child) => _active
        ? PdfWorkspace(
            chrome: snapshot.chrome,
            commands: snapshot.commands,
            enabledFeatures: snapshot.enabledFeatures.intersection({
              'pdf.read',
              'pdf.view',
            }),
            initialBytes: bytes,
            openExternalLink: openExternalLink,
            initialName: name,
          )
        : const Center(child: Text('PDF plugin disabled')),
  );
  @override
  Widget buildResourceEditor(
    BuildContext context,
    String handlerId,
    ResourceEditorSession session,
  ) {
    if (handlerId != resourceHandlers.single.id)
      throw StateError('Unknown PDF resource handler');
    return _surface(Uint8List.fromList(session.bytes), session.record.name);
  }

  @override
  Widget buildEditor(BuildContext context, OpenMuseResource resource) {
    final data = resource.uri.data;
    if (data == null || data.mimeType != 'application/pdf')
      throw UnsupportedError('Host-authorized PDF bytes required');
    return _surface(data.contentAsBytes(), resource.displayName);
  }

  @override
  Future<void> activate(OpenMusePluginContext context) async {
    _active = true;
    notifyListeners();
  }

  @override
  Future<void> deactivate() async {
    _active = false;
    notifyListeners();
  }

  @override
  Widget? buildPanel(BuildContext context, String panelId) => null;
}
