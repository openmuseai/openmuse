import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';

void main() {
  Map<String, dynamic> release(String name) =>
      jsonDecode(File('assets/releases/$name.json').readAsStringSync())
          as Map<String, dynamic>;

  test('installed default resolves only an available service region', () {
    final data = release('overseas');
    expect(InstalledRelease.parse(jsonEncode(data)).defaultRegion, 'us');
    for (final unavailable in ['cn', 'unconfigured', '']) {
      data['defaultRegion'] = unavailable;
      expect(
        () => InstalledRelease.parse(jsonEncode(data)),
        throwsFormatException,
      );
    }
  });

  test('a fixed domestic release cannot default to a different region', () {
    final data = release('china');
    expect(InstalledRelease.parse(jsonEncode(data)).defaultRegion, 'cn');
    data['defaultRegion'] = 'us';
    expect(
      () => InstalledRelease.parse(jsonEncode(data)),
      throwsFormatException,
    );
  });
}
