import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:pdf_rebuild_flutter/pdf_edit_backend.dart'
    show registerPdfFallbackFont;
import 'package:openmuse_pdf_product/openmuse_pdf_product.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:pdf_rebuild_flutter/main.dart'
    show PdfWorkspace, PdfWorkspaceController;

/// Optional compiled application contribution. Resource authority stays in Host.
final class OpenMusePdfComponent extends ChangeNotifier
    implements OpenMusePlugin, OpenMuseResourceHandlerContributor {
  OpenMusePdfComponent(this.snapshot, {this.openExternalLink});
  final Future<void> Function(Uri)? openExternalLink;
  final VerifiedPdfProduct snapshot;
  bool _active = false;
  static bool _fontLicenseRegistered = false;
  static Future<OpenMusePdfComponent> loadBundled({
    Future<void> Function(Uri)? openExternalLink,
  }) async {
    if (!_fontLicenseRegistered) {
      LicenseRegistry.addLicense(() async* {
        const fonts = 'packages/openmuse_pdf_component/assets/fonts/';
        yield LicenseEntryWithLineBreaks(
          ['Noto Sans CJK SC'],
          '${await rootBundle.loadString('${fonts}NOTICE.txt')}\n${await rootBundle.loadString('${fonts}OFL.txt')}',
        );
      });
      _fontLicenseRegistered = true;
    }
    if (!kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS)) {
      final font = await rootBundle.load(
        'packages/openmuse_pdf_component/assets/fonts/NotoSansCJKsc-Regular.otf',
      );
      if (!registerPdfFallbackFont(Uint8List.sublistView(font))) {
        throw StateError(
          'PDF bundled CJK fallback font could not be registered',
        );
      }
    }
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
    permissions: const {
      'filesystem.workspace.read',
      'filesystem.workspace.write',
    },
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
      editable: true,
      priority: 110,
    ),
  ];
  @override
  Future<bool> probeResource(
    ResourceRecord record,
    ResourceOpenIntent intent,
  ) async =>
      _active &&
      (intent == ResourceOpenIntent.view ||
          intent == ResourceOpenIntent.edit) &&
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
    return _PdfSessionSurface(
      key: ObjectKey(session),
      plugin: this,
      session: session,
    );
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

/// The Host owns resource authority and persistence. The product owns editing.
class _PdfSessionSurface extends StatefulWidget {
  const _PdfSessionSurface({
    super.key,
    required this.plugin,
    required this.session,
  });
  final OpenMusePdfComponent plugin;
  final ResourceEditorSession session;
  @override
  State<_PdfSessionSurface> createState() => _PdfSessionSurfaceState();
}

class _PdfSessionSurfaceState extends State<_PdfSessionSurface> {
  final _controller = PdfWorkspaceController();
  late final Future<void> Function() _flush = _controller.flushPendingChanges;
  late final Future<bool> Function() _back = _requestBack;

  @override
  void initState() {
    super.initState();
    final session = widget.session;
    if (session.flushPendingChanges != null ||
        session.onNavigationBack != null) {
      throw StateError('PDF resource already owns a close barrier');
    }
    session.flushPendingChanges = _flush;
    session.onNavigationBack = _back;
  }

  Future<bool> _requestBack() async {
    if (!_controller.isAttached) return widget.session.dirty;
    if (!await _controller.requestClose()) return true;
    // requestClose returns true only after a successful save or explicit discard.
    if (widget.session.dirty) widget.session.discardChangesForClose();
    return false;
  }

  void _dirtyChanged(bool dirty) => widget.session.markDirty(dirty);

  Future<void> _saveOriginal(Uint8List bytes) async {
    final session = widget.session;
    if (!widget.plugin._active ||
        !session.isPresentationActive ||
        !session.allowEditing ||
        session.opened.fromSnapshot) {
      throw const ResourceFailure('READ_ONLY');
    }
    session.enterEditing();
    await session.commit(bytes);
  }

  Future<void> _saveCopy(Uint8List bytes, String name) async {
    final session = widget.session;
    final save = session.saveCopyContent;
    if (!widget.plugin._active ||
        !session.isPresentationActive ||
        save == null) {
      throw const ResourceFailure('RESOURCE_SESSION_CLOSED');
    }
    var stem = name.toLowerCase().endsWith('.pdf')
        ? name.substring(0, name.length - 4)
        : name;
    if (stem.length > 120) stem = stem.substring(0, 120);
    await save(
      '$stem-copy-${DateTime.now().microsecondsSinceEpoch}.pdf',
      bytes,
    );
  }

  @override
  void dispose() {
    final session = widget.session;
    if (session.flushPendingChanges == _flush)
      session.flushPendingChanges = null;
    if (session.onNavigationBack == _back) session.onNavigationBack = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.plugin,
    builder: (context, _) => Stack(
      fit: StackFit.expand,
      children: [
        // Keep the editing session mounted when disabled, including dirty input.
        Offstage(
          offstage: !widget.plugin._active,
          child: PdfWorkspace(
            controller: _controller,
            onUnsavedChangesChanged: _dirtyChanged,
            saveDocument: widget.session.allowEditing ? _saveOriginal : null,
            saveCopyDocument: widget.session.saveCopyContent == null
                ? null
                : _saveCopy,
            chrome: widget.plugin.snapshot.chrome,
            commands: {
              for (final entry in widget.plugin.snapshot.commands.entries)
                if (widget.session.allowEditing || entry.key != 'pdf.file.save')
                  entry.key: entry.value,
            },
            enabledFeatures: widget.plugin.snapshot.enabledFeatures
                .intersection({
                  'pdf.read',
                  'pdf.view',
                  if (widget.session.allowEditing &&
                      !widget.session.opened.fromSnapshot)
                    'pdf.textEdit',
                }),
            initialBytes: Uint8List.fromList(widget.session.bytes),
            initialName: widget.session.record.name,
            openExternalLink: widget.plugin.openExternalLink,
          ),
        ),
        if (!widget.plugin._active)
          const Center(child: Text('PDF plugin disabled')),
      ],
    ),
  );
}
