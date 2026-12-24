import 'dart:convert';
import 'dart:math';
import 'dart:io' show Platform;
import 'android_authorization_return.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'additional_auth_policy.dart';
import 'auth_models.dart';
import 'auth_ports.dart';

/// Initialized only by an explicit login action after the app's consent gate.
final class NativeDouyinAuthorization implements DouyinAuthorization {
  NativeDouyinAuthorization({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('io.openmuse/auth/douyin');

  final MethodChannel _channel;
  int _revision = 0;
  bool _active = false;

  @override
  Future<String> authorize({bool joinPreviewWhitelist = false}) async {
    if (_active) {
      throw const AuthFailure(
        AuthFailureKind.unavailable,
        'Sign-in is in progress.',
      );
    }
    _active = true;
    final revision = ++_revision;
    try {
      // Douyin requires both scopes in the same request to bind a preview
      // user. A whitelist-only callback does not establish that binding.
      return await _request(
        joinPreviewWhitelist ? 'user_info,trial.whitelist' : 'user_info',
        revision,
      );
    } on PlatformException catch (error) {
      if (kDebugMode) {
        final details = error.details;
        final sdkCode = details is Map ? details['sdkErrorCode'] : null;
        debugPrint(
          'OpenMuseDouyin authorization_failed sdkCode=${sdkCode is int ? sdkCode : "unavailable"}',
        );
      }
      throw AuthFailure(
        error.code == 'canceled'
            ? AuthFailureKind.canceled
            : AuthFailureKind.unavailable,
        'Douyin authorization did not complete.',
      );
    } on MissingPluginException {
      throw const AuthFailure(
        AuthFailureKind.unavailable,
        'Douyin authorization is unavailable.',
      );
    } finally {
      if (_revision == revision) _active = false;
    }
  }

  Future<String> _request(String scope, int revision) async {
    _check(revision);
    if (kDebugMode) debugPrint('OpenMuseDouyin authorize scope=$scope');
    final state = base64Url
        .encode(List.generate(32, (_) => Random.secure().nextInt(256)))
        .replaceAll('=', '');
    final started = DateTime.now();
    final Map<Object?, Object?>? response;
    try {
      Future<Map<Object?, Object?>?> launch() => _channel
          .invokeMapMethod<Object?, Object?>('authorize', {
            'state': state,
            'scope': scope,
          })
          .timeout(GoTruePkceTransaction.maxAge);
      response = Platform.isAndroid
          ? await AndroidAuthorizationReturn().wait(launch)
          : await launch();
    } catch (_) {
      if (_revision == revision) await cancel();
      rethrow;
    }
    _check(revision);
    final age = DateTime.now().difference(started);
    final code = response?['code'];
    if (age.isNegative ||
        age > GoTruePkceTransaction.maxAge ||
        response?['state'] != state) {
      throw const AuthFailure.invalidResponse();
    }
    if (code is! String ||
        !RegExp(r'^[A-Za-z0-9._~-]{1,2048}$').hasMatch(code)) {
      throw const AuthFailure.invalidResponse();
    }
    if (kDebugMode) debugPrint('OpenMuseDouyin native_authorized');
    return code;
  }

  void _check(int revision) {
    if (_revision != revision || !_active) {
      throw const AuthFailure(
        AuthFailureKind.canceled,
        'Sign-in was canceled.',
      );
    }
  }

  @override
  Future<void> cancel() async {
    _revision++;
    _active = false;
    try {
      await _channel
          .invokeMethod<void>('cancel')
          .timeout(const Duration(seconds: 2));
    } catch (_) {
      /* Already invalidated. */
    }
  }
}
