import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';

void main() {
  Map<String, dynamic> snapshot(String region) =>
      (jsonDecode(File('assets/deployments/$region.json').readAsStringSync())
              as Map)['snapshot']
          as Map<String, dynamic>;

  test('website workspace endpoint is pinned to the local deployment', () {
    final cn = snapshot('china');
    final config = RuntimeConfig.fromJson(cn);
    expect(config.websiteBootstrapOrigin?.origin, 'https://app.openmuseai.com');
    expect(
      config.serviceUri(ServiceId.cloud).origin,
      'https://cn.openmuseai.com',
    );
    expect(
      RuntimeConfig.fromJson(snapshot('global-us')).websiteBootstrapOrigin,
      isNull,
    );
    (cn['authentication'] as Map).remove('websiteBootstrapOrigin');
    expect(RuntimeConfig.fromJson(cn).websiteBootstrapOrigin, isNull);
  });

  test(
    'a bootstrap origin cannot supply credentials, an HTTP path or a query',
    () {
      for (final bad in [
        'http://invalid.example',
        'https://user@invalid.example',
        'https://invalid.example/other',
        'https://invalid.example/?a=1',
        'https://invalid.example/#x',
      ]) {
        final cn = snapshot('china');
        (cn['authentication'] as Map)['websiteBootstrapOrigin'] = bad;
        expect(() => RuntimeConfig.fromJson(cn), throwsFormatException);
      }
    },
  );
}
