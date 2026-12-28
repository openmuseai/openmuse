import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:openmuse_i18n/openmuse_i18n.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'bundled_deliveries.dart';

const developerConfigBuild = bool.fromEnvironment('OPENMUSE_INTERNAL_CONFIG');
const _validationKeys = {
  'cn': (
    'om-cn-validation-20261228',
    'g0qwRjZjojM0laRdI-B6fkH93lY242FzHxJjlTRJ5dw',
  ),
  'us': (
    'om-us-validation-20261228',
    'agi0EqzSAnsWq2kRgI8ESPStmYTO5VxuhOagWu1CYg4',
  ),
};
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

Future<({bool? enabled, Duration ttl, Map<String, dynamic> data})>
readTaskDecision({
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
    return (enabled: null, ttl: ttl, data: d);
  }
  final allowed =
      d['reason'] == 'matched' &&
      d['configuration']?['settings']?['features']?[taskConversationKey] ==
          true;
  return (enabled: allowed, ttl: ttl, data: d);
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

// A catalog is not a set of matches. Never guess audience membership offline.
Map<String, Object?>? localDelivery(String? scope) {
  final snapshot = bundledDeliveries[scope];
  if (snapshot == null) return null;
  final items = (snapshot['catalog'] as List)
      .where((item) => item['configId'] == snapshot['fallback'])
      .toList();
  final value = items.isEmpty
      ? false
      : items.single['config']['settings']['features'][taskConversationKey] ==
            true;
  return {
    'scope': scope,
    'sequence': snapshot['sequence'],
    'source': 'local',
    'configId': snapshot['fallback'],
    'moduleId': taskConversationKey,
    'configurations': items,
    'value': value,
  };
}

/// One instance per authenticated identity. Never cache decisions across users.
final class TaskConversationGate extends ChangeNotifier {
  TaskConversationGate(this.runtime, this.subject, this.token, this.onChanged) {
    if (subject != null) {
      _diagnostic = localDelivery(baseScope);
      _decision = _diagnostic?['value'] as bool?;
    }
  }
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
  String? _selected;
  String? get baseScope => taskScope(runtime.client.bundle.snapshot);
  String? get scope => _selected ?? baseScope;
  bool get loading => _running;
  bool get closed => _disposed;
  bool get authenticated => subject != null && !closed;
  bool unlocked = false;
  bool failed = false;
  Map<String, Object?>? _diagnostic;
  Map<String, Object?>? get diagnostic => _diagnostic;
  String get region => baseScope?.split('-').first ?? '';
  String get stage => scope?.split('-').last ?? '';
  Future<bool> selectStage(String stage) async {
    if (!developerConfigBuild ||
        !unlocked ||
        !authenticated ||
        baseScope == null ||
        !const ['test', 'gray', 'production'].contains(stage)) {
      return false;
    }
    return _fetch('$region-$stage');
  }

  void clearDecision() {
    if (!developerConfigBuild || !unlocked || _disposed || _running) return;
    _expiry?.cancel();
    _diagnostic = null;
    // Clearing the local decision must never grant a denied feature.
    _decision = false;
    failed = false;
    _sync();
    notifyListeners();
  }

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
    await _fetch(scope);
  }

  Future<bool> _fetch(String? target) async {
    final id = subject;
    if (_running || _disposed || id == null || target == null) {
      return false;
    }
    final bundle = runtime.client.bundle;
    final origin = bundle.snapshot.serviceUri(ServiceId.auth);
    if (origin.scheme != 'https' ||
        bundle.publicKeys.isEmpty ||
        !bundle.discoveryUris.any((u) => u.origin == origin.origin)) {
      return false;
    }
    _running = true;
    var success = false;
    if (developerConfigBuild) notifyListeners();
    try {
      runtime.checkNetwork();
      final access = await token();
      if (_disposed || access == null || access.isEmpty) return false;
      final pkg = await PackageInfo.fromPlatform();
      if (_disposed ||
          runtime.network.serviceUri(ServiceId.auth).origin != origin.origin) {
        return false;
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
              'aggregate': true,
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
            if (out.length + part.length > 1024 * 1024) {
              throw const FormatException('Decision too large');
            }
            return out..addAll(part);
          });
      if (_disposed || response.statusCode != 200) return false;
      final now = runtime.client.effectiveTime;
      final pin =
          taskDecisionKeys[target] ??
          (developerConfigBuild && baseScope!.endsWith('-production')
              ? _validationKeys[region]
              : null);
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
      if (_disposed) return false;
      // Replace the entire snapshot, including an empty match list.
      final data = next.data;
      final seq = data['sequence'];
      final previous = _diagnostic;
      if (seq is! int ||
          seq < 1 ||
          (previous?['scope'] == target &&
              seq < (previous!['sequence'] as int))) {
        return false;
      }
      final config = data['configuration'];
      _diagnostic = {
        'source': 'online',
        'projectId': bundle.snapshot.json['productId'],
        'moduleId': taskConversationKey,
        'scope': target,
        'sequence': data['sequence'],
        'reason': data['reason'],
        'configId': config?['configId'],
        'value': next.enabled,
        'expires': DateTime.fromMillisecondsSinceEpoch(
          data['expires'] * 1000,
          isUtc: true,
        ).toIso8601String(),
        'os': Platform.isIOS ? 'iOS' : 'Android',
        'version': pkg.version,
        'channel': distributionName(
          const String.fromEnvironment('OPENMUSE_DISTRIBUTION_CHANNEL'),
          Platform.isIOS,
        ),
        'configurations': data['configurations'] ?? const [],
      };
      _selected = target;
      _decision = next.enabled;
      _expiry?.cancel();
      _expiry = Timer(next.ttl, () {
        if (next.enabled == true) _decision = false;
        _diagnostic = null;
        _sync();
        if (developerConfigBuild && !_disposed) notifyListeners();
      });
      success = true;
      _sync();
      return true;
    } on Object {
      // Preserve a deny or expire a previous grant. Older overseas deployments
      // without the decision endpoint continue with their existing policy.
      return false;
    } finally {
      _running = false;
      failed = !success;
      if (developerConfigBuild && !_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    runtime.removeListener(_sync);
    _poll?.cancel();
    _expiry?.cancel();
    _diagnostic = null;
    _client.close();
    super.dispose();
  }
}
