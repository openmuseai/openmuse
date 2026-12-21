import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'package:openmuse_remote_agent/openmuse_remote_agent.dart';
import 'package:web/web.dart' as web;

@JS('window.showSaveFilePicker')
external JSPromise<web.FileSystemFileHandle> _pick(JSObject options);

/// True for a committed file, false for a browser-managed download and null
/// for a cancelled picker. Never turn a cancelled/denied save into a download.
Future<bool?> pickAndSave(
  TaskArtifact file,
  Future<TaskFile> Function() read,
  bool Function() current,
) async {
  if (!current()) return null;
  final picker = web.window.getProperty<JSAny?>('showSaveFilePicker'.toJS);
  if (web.window.isSecureContext && picker.isA<JSFunction>()) {
    final web.FileSystemFileHandle handle;
    try {
      // Retain transient user activation. No network await before this call.
      handle = await _pick(
        {
              'suggestedName': file.name,
              'types': [
                {
                  'accept': {
                    file.mediaType: [
                      '.${file.name.split('.').last.toLowerCase()}',
                    ],
                  },
                },
              ],
            }.jsify()!
            as JSObject,
      ).toDart;
    } catch (error) {
      if ((error as JSAny).isA<web.DOMException>() &&
          (error as web.DOMException).name == 'AbortError') {
        return null;
      }
      rethrow;
    }
    if (!current()) return null;
    final result = await read();
    if (!current()) return null;
    final output = await handle.createWritable().toDart;
    try {
      if (!current()) throw StateError('CLOUD_SESSION_CHANGED');
      await output.write(result.bytes.toJS).toDart;
      if (!current()) throw StateError('CLOUD_SESSION_CHANGED');
      await output.close().toDart;
    } catch (_) {
      try {
        await output.abort().toDart;
      } catch (_) {}
      rethrow;
    }
    return true;
  }
  final result = await read();
  if (!current()) return null;
  final blob = web.Blob(
    [result.bytes.toJS].toJS,
    web.BlobPropertyBag(type: file.mediaType),
  );
  final url = web.URL.createObjectURL(blob);
  final anchor = web.HTMLAnchorElement()
    ..href = url
    ..download = file.name;
  try {
    web.document.body!.appendChild(anchor);
    anchor.click();
  } finally {
    anchor.remove();
    Timer(const Duration(seconds: 30), () => web.URL.revokeObjectURL(url));
  }
  return false;
}
