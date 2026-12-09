import 'dart:async';
import 'dart:io';
import 'package:android_intent_plus/android_intent.dart';
import 'package:android_intent_plus/flag.dart';
import 'package:flutter/services.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';
import 'package:flutter_web_auth_2_platform_interface/flutter_web_auth_2_platform_interface.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'auth_models.dart';
import 'auth_ports.dart';
import 'additional_auth_policy.dart';

/// OS authorization session on Apple/Android; loopback + system browser on
/// Windows/Linux. This port never receives or stores account access tokens.
final class NativeGoTrueOAuthBrowser implements GoTrueOAuthBrowser {
  NativeGoTrueOAuthBrowser({Future<void> Function()? returnToApplication})
    : _returnToApplication =
          returnToApplication ??
          (Platform.isAndroid ? _returnToAndroidApplication : _noReturnNeeded);

  final Future<void> Function() _returnToApplication;
  Completer<Uri>? _pending;
  HttpServer? _server;
  Future<void>? _cleanupTask;

  static Future<void> _noReturnNeeded() async {}

  static Future<void> _returnToAndroidApplication() async {
    // The pinned auth SDK can leave a Custom Tab in front after its callback
    // arrives in a separate task (upstream flutter_web_auth_2#220). Return via
    // our Activity context before credential I/O; never change task affinities.
    final package = (await PackageInfo.fromPlatform()).packageName;
    if (package.isEmpty) throw StateError('Application identity unavailable');
    await AndroidIntent(
      action: 'android.intent.action.MAIN',
      category: 'android.intent.category.LAUNCHER',
      package: package,
      flags: [Flag.FLAG_ACTIVITY_CLEAR_TOP, Flag.FLAG_ACTIVITY_SINGLE_TOP],
    ).launch();
  }

  @override
  Uri get callbackUri => Platform.isWindows || Platform.isLinux
      ? Uri.parse('http://127.0.0.1:43879/openmuse/oauth/callback')
      : Uri.parse('openmuse-auth://callback/complete');

  @override
  Future<Uri> authenticate(Uri authorizationUri) async {
    if (_pending != null)
      throw const AuthFailure(
        AuthFailureKind.unavailable,
        'Another sign-in is in progress.',
      );
    final redirectValue = authorizationUri.queryParameters['redirect_to'];
    final redirect = redirectValue == null ? null : Uri.tryParse(redirectValue);
    if (redirect == null) {
      throw const AuthFailure(
        AuthFailureKind.invalidConfiguration,
        'The sign-in callback is missing.',
      );
    }
    final pending = Completer<Uri>();
    _pending = pending;
    _cleanupTask = null;
    // Attach the error listener before platform callbacks can complete.
    final result = pending.future.timeout(GoTruePkceTransaction.maxAge);
    unawaited(() async {
      try {
        if (Platform.isWindows || Platform.isLinux) {
          final server = await HttpServer.bind(
            InternetAddress.loopbackIPv4,
            callbackUri.port,
            shared: false,
          );
          if (!identical(_pending, pending) || pending.isCompleted) {
            await server.close(force: true);
            return;
          }
          _server = server;
          server.listen((request) async {
            final valid =
                request.method == 'GET' &&
                request.uri.path == callbackUri.path &&
                request.requestedUri.origin == callbackUri.origin &&
                request.uri.toString().length <= 4096 &&
                request.uri.queryParameters['openmuse_state'] ==
                    redirect.queryParameters['openmuse_state'];
            request.response.statusCode = valid ? 200 : 404;
            request.response.headers.set('Cache-Control', 'no-store');
            request.response.headers.set('Referrer-Policy', 'no-referrer');
            request.response.headers.contentType = ContentType.text;
            request.response.write(
              valid
                  ? '请返回 OpenMuse 继续。 Return to OpenMuse to continue.'
                  : 'Not found',
            );
            await request.response.close();
            if (valid && identical(_pending, pending) && !pending.isCompleted) {
              pending.complete(callbackUri.replace(query: request.uri.query));
            }
          });
          if (!await launchUrl(
            authorizationUri,
            mode: LaunchMode.externalApplication,
          )) {
            throw const AuthFailure(
              AuthFailureKind.unavailable,
              'The browser could not be opened.',
            );
          }
        } else {
          final value = await FlutterWebAuth2.authenticate(
            url: authorizationUri.toString(),
            callbackUrlScheme: callbackUri.scheme,
            options: const FlutterWebAuth2Options(
              preferEphemeral: true,
              useWebview: false,
              timeout: GoTruePkceTransaction.maxAgeSeconds,
            ),
          );
          if (identical(_pending, pending) && !pending.isCompleted) {
            final callback = Uri.parse(value);
            await _returnToApplication();
            if (identical(_pending, pending) && !pending.isCompleted) {
              pending.complete(callback);
            }
          }
        }
      } on PlatformException catch (error) {
        if (!pending.isCompleted)
          pending.completeError(
            AuthFailure(
              error.code == 'CANCELED'
                  ? AuthFailureKind.canceled
                  : AuthFailureKind.unavailable,
              'Sign-in was canceled or could not be opened.',
            ),
          );
      } on Object {
        if (!pending.isCompleted)
          pending.completeError(
            const AuthFailure(
              AuthFailureKind.unavailable,
              'The sign-in browser is unavailable.',
            ),
          );
      }
    }());
    try {
      return await result;
    } on TimeoutException {
      throw const AuthFailure(
        AuthFailureKind.canceled,
        'The sign-in request expired.',
      );
    } finally {
      if (identical(_pending, pending)) {
        await _cleanup();
        _pending = null;
      }
    }
  }

  Future<void> _cleanup() => _cleanupTask ??= _performCleanup();

  Future<void> _performCleanup() async {
    await _server?.close(force: true);
    _server = null;
    if (!(Platform.isWindows || Platform.isLinux)) {
      try {
        await FlutterWebAuth2Platform.instance.clearAllDanglingCalls();
      } on Object {
        /* The transaction is invalidated even if OS cleanup fails. */
      }
    }
  }

  @override
  Future<void> cancel() async {
    final pending = _pending;
    if (pending == null) return;
    if (!pending.isCompleted)
      pending.completeError(
        const AuthFailure(AuthFailureKind.canceled, 'Sign-in canceled.'),
      );
    await _cleanup();
  }
}
