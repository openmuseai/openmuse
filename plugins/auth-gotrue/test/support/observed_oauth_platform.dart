import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_web_auth_2_platform_interface/flutter_web_auth_2_platform_interface.dart';

void Function() installObservedOAuthPlatform(
  FutureOr<void> Function(Map<String, Object?>) observe,
) {
  final previous = FlutterWebAuth2Platform.instance;
  final observed = ObservedOAuthPlatform(delegate: previous, observe: observe);
  FlutterWebAuth2Platform.instance = observed;
  return () {
    if (identical(FlutterWebAuth2Platform.instance, observed)) {
      FlutterWebAuth2Platform.instance = previous;
    }
  };
}

/// Delegates to the real OS adapter. Only bounded callback-shape metadata leaves
/// this test helper; authorization URLs, codes, nonces and fragments never do.
final class ObservedOAuthPlatform extends FlutterWebAuth2Platform {
  ObservedOAuthPlatform({required this.delegate, required this.observe});

  final FlutterWebAuth2Platform delegate;
  final FutureOr<void> Function(Map<String, Object?>) observe;

  @override
  Future<String> authenticate({
    required String url,
    required String callbackUrlScheme,
    required Map<String, dynamic> options,
  }) async {
    final expected = Uri.parse(Uri.parse(url).queryParameters['redirect_to']!);
    final watch = Stopwatch()..start();
    late final String returned;
    try {
      returned = await delegate.authenticate(
        url: url,
        callbackUrlScheme: callbackUrlScheme,
        options: options,
      );
    } on PlatformException catch (error) {
      await observe({
        'elapsedSeconds': watch.elapsed.inSeconds,
        'platformReturnedError': true,
        'platformErrorCode':
            const {
              'CANCELED',
              'EUNKNOWN',
              'ACQUIRE_ROOT_VIEW_CONTROLLER_FAILED',
            }.contains(error.code)
            ? error.code
            : 'unrecognized',
      });
      rethrow;
    }
    watch.stop();
    final actual = Uri.tryParse(returned);
    const allowedKeys = {
      'code',
      'openmuse_state',
      'error',
      'error_code',
      'error_description',
    };
    final query = actual?.queryParametersAll ?? const <String, List<String>>{};
    await observe({
      'elapsedSeconds': watch.elapsed.inSeconds,
      'uriParsed': actual != null,
      'schemeMatches': actual?.scheme == expected.scheme,
      'hostMatches': actual?.host == expected.host,
      'pathMatches': actual?.path == expected.path,
      'portMatches': actual?.port == expected.port,
      'hasUserInfo': actual?.userInfo.isNotEmpty,
      'hasFragment': actual?.hasFragment,
      'fragmentIsEmpty': actual?.fragment.isEmpty,
      'knownQueryKeys': query.keys.where(allowedKeys.contains).toList()..sort(),
      'unknownQueryKeyCount': query.keys
          .where((v) => !allowedKeys.contains(v))
          .length,
      'hasRepeatedQueryKeys': query.values.any((v) => v.length != 1),
      'nonceMatches':
          actual?.queryParameters['openmuse_state'] ==
          expected.queryParameters['openmuse_state'],
      'hasNonEmptyCode': actual?.queryParameters['code']?.isNotEmpty == true,
      'providerReturnedError': query.containsKey('error'),
    });
    return returned;
  }

  @override
  Future<void> clearAllDanglingCalls() async {
    await delegate.clearAllDanglingCalls();
  }
}
