import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:openmuse_i18n/openmuse_i18n.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';
import 'package:package_info_plus/package_info_plus.dart';

const taskConversationKey = 'tasks.conversation.enabled';

// Online keys authorize short-lived task decisions only, never deployment
// bundles, authentication endpoints or language packs.
const taskDecisionKeys = {
  'cn-production': (
    'om-cn-task-20261228',
    'f8wttPZdcO5miZ67MyAYrf3cw0B6Tk6Y1gtbG-IR8G0',
  ),
  'us-production': (
    'om-us-task-20261228',
    'fa6EwWzndlwHSNZPcp_7QDDZ0mSTg_9Dlk5sxz64CCQ',
  ),
};

String? taskScope(RuntimeConfig config) {
  final region = (config.json['scope'] as Map)['dataRegion'];
  if (region != 'cn' && region != 'us') return null;
  final env = switch (config.json['environment']) {
    'production' => 'production',
    'test' || 'development' => 'test',
    'staging' || 'gray' => 'gray',
    _ => null,
  };
  return env == null ? null : '$region-$env';
}

// A missing key in the generic feature registry normally means enabled.
// Never inherit that default for an unknown or restricted distribution.
bool taskAvailable(String? scope, {bool? global, bool? targeted}) {
  if (scope == null || global == false) {
    return false;
  }
  // Domestic production waits for an authenticated, signed decision.
  if (scope == 'cn-production') return targeted == true;
  return targeted ?? global ?? scope.startsWith('us-');
}

Future<({bool? enabled, Duration ttl})> readTaskDecision({
  required String jws,
  required SignedConfigVerifier verifier,
  required String subject,
  required String nonce,
  required String scope,
  required DateTime now,
}) async {
  final d = await verifier.verifyFeatureDecision(jws);
  final seconds = now.millisecondsSinceEpoch ~/ 1000;
  final expires = d['expires'];
  if (d['key'] != taskConversationKey ||
      d['scope'] != scope ||
      d['sub'] != subject ||
      d['nonce'] != nonce ||
      expires is! int ||
      expires <= seconds ||
      expires > seconds + 360) {
    throw const FormatException('Invalid task decision binding');
  }
  final ttl = DateTime.fromMillisecondsSinceEpoch(
    expires * 1000,
    isUtc: true,
  ).difference(now);
  if (d['reason'] == 'unmanaged' && d['configuration'] == null) {
    return (enabled: null, ttl: ttl);
  }
  final allowed =
      d['reason'] == 'matched' &&
      d['configuration']?['settings']?['features']?[taskConversationKey] ==
          true;
  return (enabled: allowed, ttl: ttl);
}

String distributionName(String channel, bool ios) {
  if (ios) return 'App Store';
  return switch (channel.toLowerCase()) {
    'android-cn' => '国内通用',
    'android-play' ||
    'google-play' ||
    'google_play' ||
    'play' ||
    'googleplay' => 'Google Play',
    'huawei' || 'appgallery' => '华为应用市场',
    'xiaomi' => '小米商店',
    'oppo' => 'OPPO 商店',
    'official' || 'website' => '官网',
    _ => channel.isEmpty ? 'unknown' : channel,
  };
}

/// One instance per authenticated identity. Never cache decisions across users.
final class TaskConversationGate {
  TaskConversationGate(this.runtime, this.subject, this.token, this.onChanged);
  final OpenMuseClientRuntime runtime;
  final String? subject;
  final Future<String?> Function() token;
  final void Function(bool) onChanged;
  Timer? _poll;
  Timer? _expiry;
  bool? _decision;
  bool _disposed = false;
  bool _running = false;
  final _client = http.Client();
  String? get scope => taskScope(runtime.client.bundle.snapshot);
  bool get enabled => taskAvailable(
    scope,
    global: runtime.presentation.settings.features[taskConversationKey],
    targeted: _decision,
  );

  void start() {
    runtime.addListener(_sync);
    _sync();
    if (scope == null || subject == null) return;
    unawaited(refresh());
    _poll = Timer.periodic(
      const Duration(minutes: 2),
      (_) => unawaited(refresh()),
    );
  }

  void _sync() {
    if (!_disposed) onChanged(enabled);
  }

  Future<void> refresh() async {
    final id = subject;
    final target = scope;
    if (_running || _disposed || id == null || target == null) {
      return;
    }
    final bundle = runtime.client.bundle;
    final origin = bundle.snapshot.serviceUri(ServiceId.auth);
    if (origin.scheme != 'https' ||
        bundle.publicKeys.isEmpty ||
        !bundle.discoveryUris.any((u) => u.origin == origin.origin)) {
      return;
    }
    _running = true;
    try {
      runtime.checkNetwork();
      final access = await token();
      if (_disposed || access == null || access.isEmpty) return;
      final pkg = await PackageInfo.fromPlatform();
      if (_disposed ||
          runtime.network.serviceUri(ServiceId.auth).origin != origin.origin) {
        return;
      }
      final random = Random.secure();
      final nonce = base64Url.encode(
        List.generate(24, (_) => random.nextInt(256)),
      );
      final req =
          http.Request('POST', origin.resolve('/v1/runtime/decisions/$target'))
            ..followRedirects = false
            ..headers.addAll({
              'Authorization': 'Bearer $access',
              'Content-Type': 'application/json',
            })
            ..body = jsonEncode({
              'key': taskConversationKey,
              'nonce': nonce,
              'channel': distributionName(
                const String.fromEnvironment('OPENMUSE_DISTRIBUTION_CHANNEL'),
                Platform.isIOS,
              ),
              'os': Platform.isIOS ? 'iOS' : 'Android',
              'ver': pkg.version,
            });
      final response = await _client
          .send(req)
          .timeout(const Duration(seconds: 6));
      final bytes = await response.stream
          .timeout(const Duration(seconds: 6))
          .fold<List<int>>([], (out, part) {
            if (out.length + part.length > 32768) {
              throw const FormatException('Decision too large');
            }
            return out..addAll(part);
          });
      if (_disposed || response.statusCode != 200) return;
      final now = runtime.client.effectiveTime;
      final pin = taskDecisionKeys[target];
      final trusted = pin == null
          ? bundle.publicKeys
          : {pin.$1: decodeConfigBase64(pin.$2)};
      final next = await readTaskDecision(
        jws: utf8.decode(bytes),
        verifier: SignedConfigVerifier(publicKeys: trusted),
        subject: id,
        nonce: nonce,
        scope: target,
        now: now,
      );
      if (_disposed) return;
      _decision = next.enabled;
      _expiry?.cancel();
      if (next.enabled == true) {
        _expiry = Timer(next.ttl, () {
          _decision = false;
          _sync();
        });
      }
      _sync();
    } on Object {
      // Preserve a deny or expire a previous grant. Older overseas deployments
      // without the decision endpoint continue with their existing policy.
    } finally {
      _running = false;
    }
  }

  void dispose() {
    _disposed = true;
    runtime.removeListener(_sync);
    _poll?.cancel();
    _expiry?.cancel();
    _client.close();
  }
}
