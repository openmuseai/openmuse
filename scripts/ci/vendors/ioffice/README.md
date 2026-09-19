# vendors/ioffice — stand-in packages

The real iOffice Word engine is **not vendored in this workspace**. Two thin
stand-ins live here so `flutter pub get` and the Windows build resolve the
`word_editor` / `word_render` path dependencies that
`frontend/appflowy_flutter/pubspec.yaml` declares:

| Path | Real package | What the stand-in does |
| --- | --- | --- |
| `word/word_render` | iOffice Word render engine (`word_core_ffi`) | Ships no renderer; exports a constant saying so. |
| `word/word_editor` | iOffice Word editor shell (ribbon, paging, selection) | Re-implements the small API surface the app compiles against (`WordEditorController`, `WordWorkspace`, `wordWebUnsupportedMessage`). |

## Behaviour in the app

`WordEditorController.engine.ffiReady` is always `false` and
`engine.source` explains why, so every Word surface renders its existing
status page ("This device does not support Word yet") instead of a canvas.
That is the same path the product already takes on any host that has no
iOffice artifacts. Nothing else in the app changes: the Office catalog entry
and the `.docx` resource surface still exist and fail gracefully.

## Replacing the stand-ins

Drop the real vendor tree in at the same paths (`vendors/ioffice/word/word_editor`
and `vendors/ioffice/word/word_render`) and delete this README's caveat — no
change to `pubspec.yaml` or to the Dart sources is required, because the package
names and the exported API are the ones the app already imports.

The API surface the app uses (keep it in sync if you shrink the stand-in):

- `WordEditorController`: `init()`, `openBytes(bytes, name:)`, `engine`
  (`ffiReady`, `source`), `status`, `envelope`, `canExportDocx`, `caretCp`,
  `selStart`, `selEnd`, `visiblePage`, `view` (`fontSizePt`, `underline`),
  `setAlign(int)`, `setFontSizePt(double)`, `setUnderline(bool)`, plus
  `ChangeNotifier` semantics (`addListener` / `removeListener` / `dispose`).
- `WordWorkspace({controller, showChrome, readOnly, onOpenDocument})`.

`wordWebUnsupportedMessage` is the app's own symbol
(`lib/plugins/word/word_status_page.dart`), so the stand-in must not export it —
that would make `word_page.dart` import the same name twice.

Callers: `lib/plugins/word/word_page.dart`,
`lib/plugins/word/word_muse_toolbar.dart`,
`lib/plugins/resource_surface/surfaces/ioffice_word_resource_surface.dart`.
