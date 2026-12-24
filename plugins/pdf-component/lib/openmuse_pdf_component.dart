import 'src/pdf_reader.dart';
import 'package:openmuse_i18n/openmuse_i18n.dart';
import 'package:pdf_rebuild_flutter/pdf_supported.dart';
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
  OpenMusePdfComponent({this.openExternalLink, this.readerOnly = false});
  final bool readerOnly;
  static bool get supported => pdfProductSupported;
  static const maxBytes = 64 * 1024 * 1024;
  final Future<void> Function(Uri)? openExternalLink;
  Future<VerifiedPdfProduct>? _snapshot;
  Future<VerifiedPdfProduct> _load() => _snapshot ??= _loadBundled();
  Widget _withProduct(Widget Function(VerifiedPdfProduct) build) =>
      FutureBuilder<VerifiedPdfProduct>(
        future: _load(),
        builder: (context, value) {
          if (value.hasError)
            return Center(
              child: Text(stringsOf(context).resourcecenterFailed()),
            );
          if (!value.hasData)
            return const Center(child: CircularProgressIndicator());
          return build(value.requireData.forLocale(stringsOf(context).locale));
        },
      );
  bool _active = false;
  static bool _fontLicenseRegistered = false;
  static Future<VerifiedPdfProduct> _loadBundled() async {
    if (!pdfProductSupported) throw const ResourceFailure('SOURCE_UNAVAILABLE');
    if (!kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS)) {
      const fontRoot = 'packages/pdf_rebuild_flutter/assets/fonts/';
      final assets = await AssetManifest.loadFromAssetBundle(rootBundle);
      final hasTrueType = assets.listAssets().contains(
        '${fontRoot}NotoSansSC.ttf',
      );
      if (!_fontLicenseRegistered) {
        LicenseRegistry.addLicense(() async* {
          const fonts = 'packages/pdf_rebuild_flutter/assets/fonts/';
          yield LicenseEntryWithLineBreaks(
            [hasTrueType ? 'Noto Sans SC' : 'Noto Sans CJK SC'],
            '${await rootBundle.loadString('${fonts}NOTICE.txt')}\n${await rootBundle.loadString('${fonts}OFL.txt')}',
          );
        });
        _fontLicenseRegistered = true;
      }
      final font = await rootBundle.load(
        hasTrueType
            ? '${fontRoot}NotoSansSC.ttf'
            : '${fontRoot}NotoSansCJKsc-Regular.otf',
      );
      if (!registerPdfFallbackFont(Uint8List.sublistView(font))) {
        throw StateError(
          'PDF bundled CJK fallback font could not be registered',
        );
      }
    }
    const prefix = 'packages/pdf_rebuild_flutter/assets/product/';
    return VerifiedPdfProduct.loadSurface(
      (name) async =>
          Uint8List.sublistView(await rootBundle.load('$prefix$name')),
    );
  }

  @override
  OpenMusePluginDescriptor get descriptor => OpenMusePluginDescriptor(
    id: 'io.openmuse/pdf',
    name: 'PDF',
    version: '0.1.33',
    runtime: OpenMusePluginRuntime.builtIn,
    activationEvents: const ['onStartup', 'onFileType:pdf'],
    permissions: {
      'filesystem.workspace.read',
      if (!readerOnly) 'filesystem.workspace.write',
    },
  );
  @override
  List<ResourceHandlerSpec> get resourceHandlers => [
    ResourceHandlerSpec(
      id: 'io.openmuse/pdf.resource',
      title: 'PDF',
      mediaTypes: const {'application/pdf'},
      extensions: const {'pdf'},
      editable: !readerOnly,
      priority: 110,
    ),
  ];
  @override
  Future<bool> probeResource(
    ResourceRecord record,
    ResourceOpenIntent intent,
  ) async =>
      pdfProductSupported &&
      _active &&
      (intent == ResourceOpenIntent.view ||
          (!readerOnly && intent == ResourceOpenIntent.edit)) &&
      resourceHandlers.single.accepts(record);
  Widget _reader(
    Uint8List bytes,
    String name, {
    ResourceEditorSession? session,
  }) {
    return _withProduct(
      (product) => ListenableBuilder(
        listenable: Listenable.merge([this, session?.lifetime]),
        builder: (context, _) {
          if (session != null && !session.isPresentationActive) {
            return const SizedBox.shrink();
          }
          if (!_active || !product.enabledFeatures.contains('pdf.read')) {
            return Center(
              child: Text(stringsOf(context).resourcecenterSourceUnavailable()),
            );
          }
          return PdfReader(
            key: ObjectKey(session ?? bytes),
            bytes: bytes,
            name: name,
            background: product.chrome.color('canvas'),
            openExternalLink: openExternalLink,
          );
        },
      ),
    );
  }

  Widget previewBytes(Uint8List bytes, {String name = 'document.pdf'}) {
    if (!_active || !pdfProductSupported) throw const ResourceFailure('DENIED');
    if (bytes.length > maxBytes)
      throw const ResourceFailure('RESOURCE_TOO_LARGE');
    if (readerOnly) return _reader(bytes, name);
    return _withProduct(
      (snapshot) => ListenableBuilder(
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
            : Center(
                child: Text(
                  stringsOf(context).resourcecenterSourceUnavailable(),
                ),
              ),
      ),
    );
  }

  @override
  Widget buildResourceEditor(
    BuildContext context,
    String handlerId,
    ResourceEditorSession session,
  ) {
    if (handlerId != resourceHandlers.single.id) {
      throw const ResourceFailure('DENIED');
    }
    if (!_active ||
        !session.isPresentationActive ||
        !resourceHandlers.single.accepts(session.record)) {
      throw const ResourceFailure('DENIED');
    }
    if (readerOnly) {
      return _reader(
        Uint8List.fromList(session.bytes),
        session.record.name,
        session: session,
      );
    }
    return _withProduct(
      (snapshot) => _PdfSessionSurface(
        snapshot: snapshot,
        key: ObjectKey(session),
        plugin: this,
        session: session,
      ),
    );
  }

  @override
  Widget buildEditor(BuildContext context, OpenMuseResource resource) {
    final data = resource.uri.data;
    if (data == null || data.mimeType != 'application/pdf')
      throw UnsupportedError('Host-authorized PDF bytes required');
    return previewBytes(data.contentAsBytes(), name: resource.displayName);
  }

  @override
  Future<void> activate(OpenMusePluginContext context) async {
    _active = true;
    notifyListeners();
  }

  @override
  Future<void> deactivate() async {
    _active = false;
    _snapshot = null;
    notifyListeners();
  }

  @override
  Widget? buildPanel(BuildContext context, String panelId) => null;
}

/// The Host owns resource authority and persistence. The product owns editing.
class _PdfSessionSurface extends StatefulWidget {
  const _PdfSessionSurface({
    super.key,
    required this.snapshot,
    required this.plugin,
    required this.session,
  });
  final VerifiedPdfProduct snapshot;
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
    listenable: Listenable.merge([widget.plugin, widget.session.lifetime]),
    builder: (context, _) => !widget.session.isPresentationActive
        ? const SizedBox.shrink()
        : Stack(
            fit: StackFit.expand,
            children: [
              // Keep the editing session mounted when disabled, including dirty input.
              Offstage(
                offstage: !widget.plugin._active,
                child: PdfWorkspace(
                  controller: _controller,
                  onUnsavedChangesChanged: _dirtyChanged,
                  saveDocument: widget.session.allowEditing
                      ? _saveOriginal
                      : null,
                  saveCopyDocument: widget.session.saveCopyContent == null
                      ? null
                      : _saveCopy,
                  chrome: widget.snapshot.chrome,
                  commands: {
                    for (final entry in widget.snapshot.commands.entries)
                      if (widget.session.allowEditing ||
                          entry.key != 'pdf.file.save')
                        entry.key: entry.value,
                  },
                  enabledFeatures: widget.snapshot.enabledFeatures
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
                Center(
                  child: Text(
                    stringsOf(context).resourcecenterSourceUnavailable(),
                  ),
                ),
            ],
          ),
  );
}
