/// Placeholder for the vendored iOffice Word editor shell.
///
/// The real package lives in `vendors/ioffice/word/word_editor` (backed by the
/// `word_render` engine). When that vendor tree is present in the workspace this
/// directory is replaced by it; the app's `pubspec.yaml` and Dart sources need no
/// change because the package name and the exported API below are what the Word
/// surfaces already compile against.
///
/// Until then, this stand-in keeps `flutter pub get` and the Windows build green
/// while shiping no engine at all: [WordEditorController.engine] always reports
/// `ffiReady == false`, and the Word surfaces already render that as their status
/// page instead of a canvas. That matches how the product treats every host that
/// has no iOffice artifacts yet.
library;

import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:word_render/word_render.dart';

// NOTE: `wordWebUnsupportedMessage` deliberately lives only in the app
// (`lib/plugins/word/word_status_page.dart`). Re-exporting it here would make
// `word_page.dart` import the same name from two libraries.

/// Result of probing the linked Word engine.
@immutable
class WordEngineInfo {
  const WordEngineInfo({required this.ffiReady, required this.source});

  /// Whether a real engine answered the probe.
  final bool ffiReady;

  /// Where the probe looked, or why the engine is unavailable.
  final String source;
}

/// Formatting/selection state the toolbar reads.
@immutable
class WordViewState {
  const WordViewState({this.fontSizePt = 11, this.underline = false});

  final double fontSizePt;
  final bool underline;
}

/// Stand-in for the vendor controller; holds state but drives no engine.
class WordEditorController extends ChangeNotifier {
  WordEditorController();

  /// Engine probe result. Always unavailable for the placeholder package.
  final WordEngineInfo engine = WordEngineInfo(
    ffiReady: wordRenderEngineAvailable,
    source: wordRenderUnavailableReason,
  );

  /// Current formatting/selection state.
  WordViewState view = const WordViewState();

  /// Human-readable status, mirroring the vendor controller's field.
  String status = wordRenderUnavailableReason;

  /// Layout envelope of the open document; stays null without an engine.
  Object? envelope;

  /// Whether the open document can be written back as .docx.
  bool canExportDocx = false;

  int caretCp = 0;
  int selStart = 0;
  int selEnd = 0;
  int visiblePage = 0;

  /// Whether an engine is linked into this build.
  bool get isReady => engine.ffiReady;

  /// Initialise the engine. A no-op for the placeholder.
  Future<void> init() async {
    status = wordRenderUnavailableReason;
    notifyListeners();
  }

  /// Open `.docx` bytes. A no-op for the placeholder.
  Future<void> openBytes(Uint8List bytes, {String? name}) async {
    status = wordRenderUnavailableReason;
    notifyListeners();
  }

  void setAlign(int alignment) {}

  void setFontSizePt(double points) {
    view = WordViewState(fontSizePt: points, underline: view.underline);
    notifyListeners();
  }

  void setUnderline(bool value) {
    view = WordViewState(fontSizePt: view.fontSizePt, underline: value);
    notifyListeners();
  }
}

/// Stand-in for the vendor workspace widget.
///
/// Renders the "engine not vendored" explanation in place of the canvas so the
/// surrounding Muse shell keeps working.
class WordWorkspace extends StatelessWidget {
  const WordWorkspace({
    super.key,
    required this.controller,
    this.showChrome = true,
    this.readOnly = false,
    this.onOpenDocument,
  });

  final WordEditorController controller;
  final bool showChrome;
  final bool readOnly;
  final VoidCallback? onOpenDocument;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.description_outlined,
              size: 40,
              color: Theme.of(context).colorScheme.outline,
            ),
            const SizedBox(height: 12),
            Text(
              wordRenderUnavailableReason,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ],
        ),
      ),
    );
  }
}
