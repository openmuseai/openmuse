import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:openmuse_i18n/openmuse_i18n.dart';
import 'package:pdf_rebuild_flutter/pdf_product_backend.dart';
import 'package:pdf_rebuild_flutter/product_pdf_document.dart';
import 'package:pdfrx/pdfrx.dart';

/// The same verified product session as the editor, without its command shell.
class PdfReader extends StatefulWidget {
  const PdfReader({
    super.key,
    required this.bytes,
    required this.name,
    required this.background,
    this.openExternalLink,
  });

  final Uint8List bytes;
  final String name;
  final Color background;
  final Future<void> Function(Uri)? openExternalLink;

  @override
  State<PdfReader> createState() => _PdfReaderState();
}

class _PdfReaderState extends State<PdfReader> {
  static int _nextId = 0;
  final _controller = PdfViewerController();
  final _backend = PdfProductBackend();
  late final Future<ProductPdfDocument> _document = _open();

  Future<ProductPdfDocument> _open() async {
    await _backend.open(widget.bytes, widget.name);
    return ProductPdfDocument.open(_backend, sourceName: 'reader-${_nextId++}');
  }

  @override
  void dispose() {
    // A route can be closed while the native document is still opening.
    unawaited(_release());
    super.dispose();
  }

  Future<void> _release() async {
    try {
      final document = await _document;
      await document.dispose();
    } catch (_) {
      // Opening errors are displayed by FutureBuilder.
    } finally {
      _backend.close();
    }
  }

  Future<void> _follow(PdfLink link) async {
    if (link.dest case final destination?) {
      await _controller.goToDest(destination);
      return;
    }
    final uri = link.url;
    if (uri == null ||
        uri.host.isEmpty ||
        !const {'http', 'https'}.contains(uri.scheme)) {
      return;
    }
    final open = widget.openExternalLink;
    if (open == null) return;
    try {
      await open(uri);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text(stringsOf(context).resourcecenterFailed())),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<ProductPdfDocument>(
    future: _document,
    builder: (context, value) {
      if (value.hasError) {
        return Center(child: Text(stringsOf(context).resourcecenterFailed()));
      }
      if (!value.hasData) {
        return const Center(child: CircularProgressIndicator());
      }
      return PdfViewer(
        PdfDocumentRefDirect(
          value.requireData,
          autoDispose: false,
          requiresBackendInitialization: false,
        ),
        controller: _controller,
        params: PdfViewerParams(
          backgroundColor: widget.background,
          linkHandlerParams: PdfLinkHandlerParams(
            onLinkTap: (link) => unawaited(_follow(link)),
            enableAutoLinkDetection: false,
          ),
        ),
      );
    },
  );
}
