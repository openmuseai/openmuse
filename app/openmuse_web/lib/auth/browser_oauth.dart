import 'dart:async';
import 'dart:js_interop';
import 'package:web/web.dart' as web;
import 'package:openmuse_auth_gotrue/openmuse_auth_gotrue_web.dart';

/// The opener owns the PKCE verifier; the same-origin callback only relays a
/// one-use code. Nothing is saved to browser storage or accepted from an iframe.
final class BrowserGoTrueOAuthBrowser implements GoTrueOAuthBrowser {
  BrowserGoTrueOAuthBrowser({web.Window? Function(Uri)? openWindow})
    : _openWindow = openWindow ?? _open;
  final web.Window? Function(Uri) _openWindow;
  static web.Window? _open(Uri uri) =>
      web.window.open(uri.toString(), '_blank', 'popup,width=500,height=700');
  Completer<Uri>? _pending;
  web.Window? _popup;
  JSFunction? _listener;
  Timer? _closed;
  @override
  Uri get callbackUri {
    final callback = Uri.parse(
      web.document.baseURI,
    ).resolve('auth-callback.html');
    if (callback.origin != Uri.base.origin) {
      throw const AuthFailure(
        AuthFailureKind.invalidConfiguration,
        'The callback must use the application origin.',
      );
    }
    return callback;
  }

  @override
  Future<Uri> authenticate(Uri authorizationUri) async {
    if (_pending != null) {
      throw const AuthFailure(
        AuthFailureKind.unavailable,
        'Another sign-in is in progress.',
      );
    }
    final expectedCallback = callbackUri;
    final pending = Completer<Uri>();
    _pending = pending;
    // Called in the original click event, before the first await.
    web.Window? popup;
    try {
      popup = _openWindow(authorizationUri);
    } on Object {
      _pending = null;
      throw const AuthFailure(
        AuthFailureKind.unavailable,
        'The sign-in window could not be opened.',
      );
    }
    if (popup == null) {
      _pending = null;
      throw const AuthFailure(
        AuthFailureKind.unavailable,
        'The sign-in window could not be opened.',
      );
    }
    final opened = popup;
    _popup = opened;
    _listener = ((web.MessageEvent event) {
      if (event.origin != expectedCallback.origin ||
          event.source != opened ||
          event.data == null ||
          !event.data.isA<JSString>()) {
        return;
      }
      final message = (event.data as JSString).toDart;
      const prefix = 'openmuse.oauth:';
      if (!message.startsWith(prefix) || message.length > 4096) return;
      final uri = Uri.tryParse(message.substring(prefix.length));
      if (uri == null ||
          !{'http', 'https'}.contains(uri.scheme) ||
          uri.host.isEmpty ||
          uri.origin != expectedCallback.origin ||
          uri.path != expectedCallback.path) {
        return;
      }
      if (!pending.isCompleted) pending.complete(uri);
    }).toJS;
    web.window.addEventListener('message', _listener);
    _closed = Timer.periodic(const Duration(milliseconds: 300), (_) {
      if (opened.closed && !pending.isCompleted) {
        pending.completeError(
          const AuthFailure(AuthFailureKind.canceled, 'Sign-in canceled.'),
        );
      }
    });
    try {
      return await pending.future.timeout(GoTruePkceTransaction.maxAge);
    } on TimeoutException {
      throw const AuthFailure(AuthFailureKind.canceled, 'Sign-in expired.');
    } finally {
      _cleanup();
      _pending = null;
    }
  }

  void _cleanup() {
    _closed?.cancel();
    _closed = null;
    if (_listener != null) web.window.removeEventListener('message', _listener);
    _listener = null;
    _popup?.close();
    _popup = null;
  }

  @override
  Future<void> cancel() async {
    final pending = _pending;
    if (pending == null) return;
    if (!pending.isCompleted) {
      pending.completeError(
        const AuthFailure(AuthFailureKind.canceled, 'Sign-in canceled.'),
      );
    }
    _cleanup();
  }
}
