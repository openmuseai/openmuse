import 'dart:convert';
import 'dart:io';

import 'package:integration_test/integration_test_driver_extended.dart';

Future<void> main() async {
  final destination = Platform.environment['UX104_DEVICE_EVIDENCE_DIR'];
  final device = Platform.environment['UX104_DEVICE_LABEL'];
  if (destination == null || !['ios', 'android'].contains(device)) {
    throw StateError('Set UX104_DEVICE_EVIDENCE_DIR and UX104_DEVICE_LABEL.');
  }
  await Directory(destination).create(recursive: true);
  await integrationDriver(
    onScreenshot: (name, bytes, [args]) async {
      if (![
            'ux104-cn-login-unchecked',
            'ux104-cn-login-disabled-providers',
          ].contains(name) ||
          bytes.isEmpty) {
        return false;
      }
      await File(
        '$destination/$device-$name.png',
      ).writeAsBytes(bytes, flush: true);
      return true;
    },
    responseDataCallback: (data) async {
      await File('$destination/$device-device-milestones.json').writeAsString(
        const JsonEncoder.withIndent('  ').convert({
          'milestones': data?['milestones'],
          'realLoginVerified': data?['realLoginVerified'] == true,
        }),
        flush: true,
      );
    },
  );
}
