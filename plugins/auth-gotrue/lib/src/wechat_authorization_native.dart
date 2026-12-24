import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:io' show Platform;
import 'android_authorization_return.dart';
import 'package:flutter/services.dart';
import 'auth_models.dart';
import 'auth_ports.dart';

/// No SDK initialization until the consented, explicit sign-in action.
final class NativeWeChatAuthorization implements WeChatAuthorization {
  NativeWeChatAuthorization({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('io.openmuse/auth/wechat');
  final MethodChannel _channel;
  int _revision = 0;
  bool _active = false;

  @override
  Future<String> authorize() async {
    if (_active) {
      throw const AuthFailure(
        AuthFailureKind.unavailable,
        'Sign-in is in progress.',
      );
    }
    _active = true;
    final revision = ++_revision;
    final state = base64Url
        .encode(List.generate(32, (_) => Random.secure().nextInt(256)))
        .replaceAll('=', '');
    final started = DateTime.now();
    try {
      Future<Map<Object?, Object?>?> launch() => _channel
          .invokeMapMethod<Object?, Object?>('authorize', {'state': state})
          .timeout(const Duration(minutes: 5));
      final reply = Platform.isAndroid
          ? await AndroidAuthorizationReturn().wait(launch)
          : await launch();
      if (!_active || revision != _revision) {
        throw const AuthFailure(
          AuthFailureKind.canceled,
          'Sign-in was canceled.',
        );
      }
      final age = DateTime.now().difference(started);
      final code = reply?['code'];
      if (age.isNegative ||
          age >= const Duration(minutes: 5) ||
          reply?['state'] != state ||
          code is! String ||
          !RegExp(r'^[A-Za-z0-9._~-]{1,2048}$').hasMatch(code)) {
        throw const AuthFailure.invalidResponse();
      }
      return code;
    } on TimeoutException {
      throw const AuthFailure(
        AuthFailureKind.canceled,
        'Authorization expired.',
      );
    } on PlatformException catch (error) {
      throw AuthFailure(
        error.code == 'canceled'
            ? AuthFailureKind.canceled
            : AuthFailureKind.unavailable,
        'WeChat authorization did not complete.',
      );
    } on MissingPluginException {
      throw const AuthFailure(
        AuthFailureKind.unavailable,
        'WeChat authorization is unavailable.',
      );
    } finally {
      if (_revision == revision) await cancel();
    }
  }

  @override
  Future<void> cancel() async {
    ++_revision;
    _active = false;
    try {
      await _channel
          .invokeMethod<void>('cancel')
          .timeout(const Duration(seconds: 2));
    } catch (_) {
      /* The request is already invalidated locally. */
    }
  }
}
