import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:openmuse_i18n/openmuse_i18n.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:pdfrx/pdfrx.dart';

import 'src/product.dart';

/// Only the host reads files. This plugin receives an authorized snapshot,
/// never a path, network credential or write capability.
final class OpenMusePdfComponent extends ChangeNotifier
    implements OpenMusePlugin, OpenMuseResourceHandlerContributor {
  static const maxBytes = 64 * 1024 * 1024;
  bool _active = false;
  int _generation = 0;

  @override
  final descriptor = OpenMusePluginDescriptor(
    id: productId,
    name: 'PDF',
    version: productVersion,
    runtime: OpenMusePluginRuntime.builtIn,
    activationEvents: const ['onStartup', 'onFileType:pdf'],
    permissions: const {'filesystem.workspace.read'},
  );

  @override
  final resourceHandlers = const [
    ResourceHandlerSpec(
      id: 'io.openmuse/pdf.resource',
      title: 'PDF',
      mediaTypes: {'application/pdf'},
      extensions: {'pdf'},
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

  @override
  Widget buildResourceEditor(
    BuildContext context,
    String handlerId,
    ResourceEditorSession session,
  ) {
    final handler = resourceHandlers.single;
    if (handler.id != handlerId ||
        !handler.accepts(session.record) ||
        !session.isPresentationActive) {
      throw const ResourceFailure('DENIED');
    }
    return _surface(session.bytes, session: session);
  }

  @override
  Widget buildEditor(BuildContext context, OpenMuseResource resource) {
    final data = resource.uri.data;
    if (data == null || data.mimeType != 'application/pdf') {
      throw const ResourceFailure('DENIED');
    }
    return _surface(data.contentAsBytes());
  }

  Widget previewBytes(Uint8List bytes) => _surface(bytes);

  Widget _surface(List<int> bytes, {ResourceEditorSession? session}) {
    if (!_active) throw const ResourceFailure('DENIED');
    if (bytes.length > maxBytes)
      throw const ResourceFailure('RESOURCE_TOO_LARGE');
    final generation = _generation;
    return ListenableBuilder(
      listenable: Listenable.merge([this, session, session?.lifetime]),
      builder: (context, child) =>
          _active &&
              generation == _generation &&
              (session?.isPresentationActive ?? true)
          ? child!
          : Center(
              child: Text(stringsOf(context).resourcecenterSourceUnavailable()),
            ),
      child: _Reader(key: ObjectKey(bytes), bytes: Uint8List.fromList(bytes)),
    );
  }

  @override
  Future<void> activate(OpenMusePluginContext context) async {
    _active = true;
    notifyListeners();
  }

  @override
  Future<void> deactivate() async {
    _active = false;
    _generation++;
    notifyListeners();
  }

  @override
  Widget? buildPanel(BuildContext context, String panelId) => null;
}

class _Reader extends StatefulWidget {
  const _Reader({required super.key, required this.bytes});
  final Uint8List bytes;
  @override
  State<_Reader> createState() => _ReaderState();
}

class _ReaderState extends State<_Reader> {
  static int _nextId = 0;
  late Future<void> _verified = verifyReader(rootBundle);
  // pdfrx shares documents by source name. Never key by filename or user data.
  String _source = 'openmuse-pdf-${_nextId++}';
  PdfViewerController _controller = PdfViewerController();
  int _page = 1;
  int _pages = 0;

  Widget _failure() {
    final strings = stringsOf(context);
    return Center(
      child: TextButton.icon(
        onPressed: () => setState(() {
          _verified = verifyReader(rootBundle);
          _source = 'openmuse-pdf-${_nextId++}';
          _controller = PdfViewerController();
          _page = 1;
          _pages = 0;
        }),
        icon: const Icon(Icons.refresh),
        label: Text(
          '${strings.resourcecenterFailed()} · ${strings.commonRetry()}',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<void>(
    future: _verified,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const Center(child: CircularProgressIndicator());
      }
      if (snapshot.hasError || widget.bytes.isEmpty) return _failure();
      final controller = _controller;
      final labels = MaterialLocalizations.of(context);
      return Column(
        children: [
          Expanded(
            child: PdfViewer.data(
              widget.bytes,
              key: ValueKey(_source),
              sourceName: _source,
              controller: controller,
              params: PdfViewerParams(
                onViewerReady: (document, _) {
                  if (mounted && controller == _controller) {
                    setState(() => _pages = document.pages.length);
                  }
                },
                onPageChanged: (page) {
                  if (mounted &&
                      controller == _controller &&
                      page != null &&
                      page != _page) {
                    setState(() => _page = page);
                  }
                },
                errorBannerBuilder: (_, _, _, _) => _failure(),
              ),
            ),
          ),
          if (_pages > 0)
            SafeArea(
              top: false,
              child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  IconButton(
                    tooltip: labels.previousPageTooltip,
                    icon: const Icon(Icons.chevron_left),
                    onPressed: _page <= 1
                        ? null
                        : () => controller.goToPage(pageNumber: _page - 1),
                  ),
                  Text('$_page / $_pages'),
                  IconButton(
                    tooltip: labels.nextPageTooltip,
                    icon: const Icon(Icons.chevron_right),
                    onPressed: _page >= _pages
                        ? null
                        : () => controller.goToPage(pageNumber: _page + 1),
                  ),
                  IconButton(
                    tooltip: '−',
                    icon: const Icon(Icons.zoom_out),
                    onPressed: () => controller.zoomDown(),
                  ),
                  IconButton(
                    tooltip: '+',
                    icon: const Icon(Icons.zoom_in),
                    onPressed: () => controller.zoomUp(),
                  ),
                ],
              ),
            ),
        ],
      );
    },
  );
}
