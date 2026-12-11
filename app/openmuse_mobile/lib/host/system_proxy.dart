import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config_io.dart';

/// Process-scoped adapter for the same lifetime as the service IO overrides.
/// The Host supplies OS transport mechanisms; installed configuration supplies
/// service identities. No authentication provider policy lives in this bridge.
final class MobileServiceProxy with WidgetsBindingObserver {
  MobileServiceProxy._();
  static final _instance = MobileServiceProxy._();
  static const _channel = MethodChannel('io.openmuse/system_proxy');
  Set<Uri> _origins = {};
  int _generation = 0;
  bool _observing = false;

  static Future<void> configure(RuntimeConfig config) async {
    if (!Platform.isAndroid) return;
    final instance = _instance;
    instance._origins = {
      config.serviceUri(ServiceId.auth),
      config.serviceUri(ServiceId.cloud),
      if (config.settings.parameters['network.dnsResolver']
          case final endpoint?)
        configHttpsUri(endpoint, 'network.dnsResolver'),
    }.map((uri) => Uri.parse(uri.origin)).toSet();
    if (!instance._observing) {
      WidgetsBinding.instance.addObserver(instance);
      instance._observing = true;
    }
    await instance._refresh();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    final generation = ++_generation;
    final origins = Set<Uri>.of(_origins);
    final routes = <Uri, List<ServiceProxyRoute>>{};
    await Future.wait(
      origins.map((origin) async {
        try {
          final value = await _channel
              .invokeMethod<Object?>('select', {'uri': origin.toString()})
              .timeout(const Duration(seconds: 3));
          routes[origin] = decodeSystemProxyRoutes(value);
        } on Object {
          // Preserve an explicit failure instead of bypassing a system policy.
          // The normal authentication boundary maps it to a friendly network tip.
          routes[origin] = const [ServiceProxyRoute.unavailable()];
        }
      }),
    );
    if (generation == _generation) installServiceProxyRoutes(routes);
  }
}

List<ServiceProxyRoute> decodeSystemProxyRoutes(Object? value) {
  if (value is! List || value.isEmpty || value.length > 16) {
    throw const FormatException('Invalid system proxy response');
  }
  return value
      .map((entry) {
        if (entry is! Map) {
          throw const FormatException('Invalid system proxy route');
        }
        if (entry['type'] == 'DIRECT') return const ServiceProxyRoute.direct();
        if (entry['type'] == 'HTTP' &&
            entry['host'] is String &&
            entry['port'] is int) {
          return ServiceProxyRoute.http(
            entry['host'] as String,
            entry['port'] as int,
          );
        }
        throw const FormatException('Unsupported system proxy route');
      })
      .toList(growable: false);
}
