/// Placeholder for the vendored iOffice Word render engine.
///
/// The real engine (`word_render`, backed by `word_core_ffi`) is vendored under
/// `vendors/ioffice/word/word_render`. When that tree is present in the
/// workspace this directory is replaced by it. Until then the app builds against
/// this placeholder, which ships no renderer at all: every engine probe reports
/// "unavailable" and the Word surfaces degrade to their status page.
///
/// Keeping the package name and the `word_editor` dependency edge intact means
/// dropping in the real vendor tree requires no change to the Flutter app's
/// `pubspec.yaml` or Dart sources.
library;

/// Whether a real Word render engine is linked into this build.
const bool wordRenderEngineAvailable = false;

/// Human-readable reason reported by engine probes when the engine is absent.
const String wordRenderUnavailableReason =
    'iOffice Word engine is not vendored in this workspace '
    '(vendors/ioffice/word/word_render).';
